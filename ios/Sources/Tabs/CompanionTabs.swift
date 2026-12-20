import SwiftUI
import ZenMailCore

struct LaterView: View {
    @Bindable var mailbox: MailboxStore
    @Binding var hidesTabBar: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [MailThreadID] = []

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                MailCollectionHeader(
                    title: "Later",
                    count: mailbox.laterThreads.count,
                    detail: "Held outside your inbox"
                )

                if mailbox.laterThreads.isEmpty {
                    MailTabEmptyState(
                        symbol: "clock",
                        title: "Nothing waiting",
                        detail: "Messages you move out of the way will stay here."
                    )
                } else {
                    MailCollectionList(
                        threads: mailbox.laterThreads,
                        bottomPadding: 24,
                        identifierPrefix: "later-thread",
                        onOpen: { thread in
                            hidesTabBar = true
                            path.append(thread.id)
                        }
                    )
                }
            }
            .background(ZenMobilePalette.surfaceSubtle.ignoresSafeArea())
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: MailThreadID.self) { threadID in
                if let thread = mailbox.laterThreads.first(where: {
                    $0.id == threadID
                }) {
                    MailThreadDetailView(
                        thread: thread,
                        mailbox: mailbox,
                        allowsReply: false,
                        onArchive: nil,
                        onLater: nil,
                        onTrash: nil,
                        onVisibilityChange: { isVisible in
                            hidesTabBar = isVisible
                        }
                    )
                } else {
                    MailTabUnavailableThread(
                        message: "This message is no longer in Later."
                    )
                }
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
        }
    }
}

struct PriorityBriefView: View {
    @Bindable var mailbox: MailboxStore
    @State private var selectedThread: CompanionThread?
    @State private var showsExplanation = false

    var body: some View {
        ZStack {
            ZenMobilePalette.surfaceSubtle
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 0) {
                    header

                    Spacer()
                        .frame(height: 15)

                    PriorityBriefSummaryCard(
                        headline: summaryHeadline,
                        explanation: summaryExplanation,
                        onExplain: { showsExplanation = true }
                    )

                    Spacer()
                        .frame(height: 14)

                    PriorityBriefListCard(
                        threads: priorityThreads,
                        onOpenThread: { selectedThread = $0 },
                        onHandleFirst: {
                            selectedThread = priorityThreads.first
                        }
                    )

                    Spacer(minLength: 20)
                }
                .padding(.horizontal, ZenMobileMetrics.screenInset)
                .padding(.top, 2)
                .frame(maxWidth: 393)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, 0, for: .scrollContent)
        }
        .fullScreenCover(item: $selectedThread) { thread in
            NavigationStack {
                VoiceReplyView(thread: thread, mailbox: mailbox)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Back", systemImage: "chevron.left") {
                                selectedThread = nil
                            }
                            .labelStyle(.iconOnly)
                        }
                    }
            }
        }
        .alert("Why these emails?", isPresented: $showsExplanation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(summaryExplanation)
        }
        .accessibilityIdentifier("priorityBrief.screen")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Priority brief")
                .font(.system(size: 27, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .frame(height: 34, alignment: .leading)

            Spacer(minLength: 8)

            Text("Today · \(Date.now.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.interactiveInk)
                .frame(width: 90, height: 32)
                .background(
                    ZenMobilePalette.surface,
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(ZenMobilePalette.border, lineWidth: 1)
                }
                .accessibilityLabel(
                    "Priority brief for today at \(Date.now.formatted(date: .omitted, time: .shortened))"
                )
        }
        .frame(height: 34)
        .accessibilityIdentifier("priorityBrief.header")
    }

    private var priorityThreads: [CompanionThread] {
        mailbox.priorityThreads
            .prefix(3)
            .map { $0 }
    }

    private var summaryHeadline: String {
        let needCount = priorityThreads.count
        let waitingCount = min(
            2,
            max(0, mailbox.inboxCount - needCount)
        )
        return "\(needCount) \(needCount == 1 ? "email needs" : "emails need") you.\n\(waitingSummary(waitingCount))"
    }

    private var summaryExplanation: String {
        guard !priorityThreads.isEmpty else {
            return "Your inbox has no messages that need immediate attention."
        }

        if mailbox.accountID == .preview {
            return "These are first because each has a time-sensitive decision or someone waiting on you."
        }

        return "Gmail marked these messages as important or starred."
    }

    private func waitingSummary(_ count: Int) -> String {
        switch count {
        case 0:
            "Nothing can wait."
        case 1:
            "One can wait."
        case 2:
            "Two can wait."
        default:
            "\(count) can wait."
        }
    }
}

struct ComposeView: View {
    @Bindable var mailbox: MailboxStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var recipients = ""
    @State private var subject = ""
    @State private var messageBody = ""
    @State private var deliveryState = ComposeDeliveryState.idle
    @FocusState private var focusedField: ComposeField?

    var body: some View {
        ZStack {
            ZenMobilePalette.surfaceSubtle
                .ignoresSafeArea()

            VStack(spacing: 0) {
                composeHeader

                ScrollView {
                    VStack(spacing: 12) {
                        addressingCard
                        messageCard

                        if deliveryState != .idle {
                            deliveryStatus
                                .transition(
                                    .move(edge: .top).combined(with: .opacity)
                                )
                        }
                    }
                    .padding(.horizontal, ZenMobileMetrics.screenInset)
                    .padding(.top, 8)
                    .padding(
                        .bottom,
                        28
                    )
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
            }
        }
        .tint(ZenMobilePalette.interactiveInk)
        .animation(
            ZenMobileMotion.quick(reduceMotion: reduceMotion),
            value: deliveryState
        )
        .onChange(of: recipients) {
            resetCompletedState()
        }
        .onChange(of: subject) {
            resetCompletedState()
        }
        .onChange(of: messageBody) {
            resetCompletedState()
        }
    }

    private var composeHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Compose")
                    .font(ZenMobileType.screenTitle)
                    .foregroundStyle(ZenMobilePalette.textPrimary)

                Text("A clear note, sent without ceremony")
                    .font(ZenMobileType.micro)
                    .foregroundStyle(ZenMobilePalette.textMuted)
            }

            Spacer(minLength: 8)

            Button {
                send()
            } label: {
                Label(sendButtonTitle, systemImage: "paperplane.fill")
                    .font(ZenMobileType.control)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(minHeight: ZenMobileMetrics.minimumHitTarget)
                    .background(
                        ZenMobilePalette.graphite,
                        in: Capsule()
                    )
            }
            .buttonStyle(ZenQuietButtonStyle())
            .disabled(!canSend || deliveryState == .sending)
            .opacity(
                canSend && deliveryState != .sending
                    ? 1
                    : 0.46
            )
            .accessibilityIdentifier("compose-send")
        }
        .padding(.horizontal, ZenMobileMetrics.screenInset)
        .frame(minHeight: 62)
        .background(ZenMobilePalette.surfaceSubtle)
    }

    private var addressingCard: some View {
        VStack(spacing: 0) {
            ComposeFieldRow(label: "To") {
                TextField(
                    "",
                    text: $recipients,
                    prompt: Text("name@example.com")
                        .foregroundStyle(ZenMobilePalette.textMuted)
                )
                    .focused($focusedField, equals: .recipients)
                    .font(ZenMobileType.body)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .tint(ZenMobilePalette.interactiveInk)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .submitLabel(.next)
                    .onSubmit {
                        focusedField = .subject
                    }
                    .accessibilityIdentifier("compose-recipients")
            }

            Divider()
                .overlay(ZenMobilePalette.border)
                .padding(.leading, 58)

            ComposeFieldRow(label: "Subject") {
                TextField(
                    "",
                    text: $subject,
                    prompt: Text("What’s this about?")
                        .foregroundStyle(ZenMobilePalette.textMuted)
                )
                    .focused($focusedField, equals: .subject)
                    .font(ZenMobileType.body)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .tint(ZenMobilePalette.interactiveInk)
                    .submitLabel(.next)
                    .onSubmit {
                        focusedField = .body
                    }
                    .accessibilityIdentifier("compose-subject")
            }
        }
        .zenCard(radius: 20)
    }

    private var messageCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text("MESSAGE")
                    .font(ZenMobileType.micro.weight(.semibold))
                    .tracking(0.8)
                    .foregroundStyle(ZenMobilePalette.textMuted)

                Spacer(minLength: 8)

                Label("Dictation & Writing Tools", systemImage: "waveform")
                    .font(ZenMobileType.micro)
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .labelStyle(.titleAndIcon)
            }

            TextEditor(text: $messageBody)
                .focused($focusedField, equals: .body)
                .font(ZenMobileType.body)
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .tint(ZenMobilePalette.interactiveInk)
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 265, alignment: .top)
                .writingToolsBehavior(.complete)
                .accessibilityLabel("Message")
                .accessibilityIdentifier("compose-message")

            Text("\(messageBody.count) characters")
                .font(ZenMobileType.micro)
                .foregroundStyle(ZenMobilePalette.textMuted)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .zenCard(radius: 22)
    }

    @ViewBuilder
    private var deliveryStatus: some View {
        switch deliveryState {
        case .idle:
            EmptyView()
        case .sending:
            ComposeStatusCard(
                symbol: "paperplane",
                title: "Sending",
                detail: "Your draft is safely queued."
            )
        case .sent:
            ComposeStatusCard(
                symbol: "checkmark",
                title: "Sent",
                detail: "Accepted by Gmail."
            )
        case let .failed(message):
            ComposeStatusCard(
                symbol: "exclamationmark",
                title: "Couldn’t send",
                detail: message,
                isError: true
            )
        }
    }

    private func send() {
        let parsedRecipients = recipients
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        let pendingDraft = ComposeDraft(
            recipients: recipients,
            subject: subject,
            body: messageBody
        )
        guard let task = mailbox.sendMessage(
            to: parsedRecipients,
            subject: subject,
            body: messageBody
        ) else {
            deliveryState = .failed(
                "Add a recipient and message before sending."
            )
            focusedField = parsedRecipients.isEmpty ? .recipients : .body
            return
        }

        recipients = ""
        subject = ""
        messageBody = ""
        focusedField = nil
        deliveryState = .sending

        Task {
            await task.value

            if let errorMessage = mailbox.actionErrorMessage {
                withAnimation(
                    ZenMobileMotion.quick(reduceMotion: reduceMotion)
                ) {
                    if draftIsEmpty {
                        recipients = pendingDraft.recipients
                        subject = pendingDraft.subject
                        messageBody = pendingDraft.body
                    }
                    deliveryState = .failed(errorMessage)
                }
            } else {
                deliveryState = .sent
            }
        }
    }

    private var canSend: Bool {
        !recipients.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !messageBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sendButtonTitle: String {
        deliveryState == .sending ? "Sending" : "Send"
    }

    private var draftIsEmpty: Bool {
        recipients.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty
            && subject.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
            && messageBody.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
    }

    private func resetCompletedState() {
        if deliveryState == .sent {
            deliveryState = .idle
        }
    }
}

private struct ComposeDraft {
    let recipients: String
    let subject: String
    let body: String
}

private enum ComposeDeliveryState: Equatable {
    case idle
    case sending
    case sent
    case failed(String)
}

private enum ComposeField: Hashable {
    case recipients
    case subject
    case body
}

private struct ComposeFieldRow<Content: View>: View {
    let label: String
    let content: () -> Content

    init(
        label: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.label = label
        self.content = content
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(ZenMobileType.metadata.weight(.semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .frame(width: 46, alignment: .leading)

            content()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
    }
}

private struct ComposeStatusCard: View {
    let symbol: String
    let title: String
    let detail: String
    var isError = false

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(
                    isError
                        ? ZenMobilePalette.dangerInk
                        : ZenMobilePalette.textSecondary
                )
                .frame(
                    width: ZenMobileMetrics.minimumHitTarget,
                    height: ZenMobileMetrics.minimumHitTarget
                )
                .background(
                    ZenMobilePalette.surfaceSubtle,
                    in: Circle()
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ZenMobileType.control)
                    .foregroundStyle(ZenMobilePalette.textPrimary)

                Text(detail)
                    .font(ZenMobileType.metadata)
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .zenCard(radius: 18)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(
            isError ? "compose-status-error" : "compose-status"
        )
    }
}

struct MailSearchView: View {
    @Bindable var mailbox: MailboxStore
    @Binding var hidesTabBar: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var path: [MailThreadID] = []
    @FocusState private var searchIsFocused: Bool

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                MailCollectionHeader(
                    title: "Search",
                    count: query.isEmpty ? nil : results.count,
                    detail: "Inbox and Later"
                )

                searchField
                    .padding(.horizontal, ZenMobileMetrics.screenInset)
                    .padding(.bottom, 10)

                if query.isEmpty {
                    MailTabEmptyState(
                        symbol: "magnifyingglass",
                        title: "Find anything",
                        detail: "Search by sender, subject, or message text."
                    )
                } else if results.isEmpty {
                    MailTabEmptyState(
                        symbol: "magnifyingglass",
                        title: "No matches",
                        detail: "Nothing in Inbox or Later matches “\(query)”."
                    )
                } else {
                    MailCollectionList(
                        threads: results,
                        bottomPadding: 24,
                        identifierPrefix: "search-thread",
                        onOpen: { thread in
                            searchIsFocused = false
                            hidesTabBar = true
                            path.append(thread.id)
                        }
                    )
                }
            }
            .background(ZenMobilePalette.surfaceSubtle.ignoresSafeArea())
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: MailThreadID.self) { threadID in
                if let thread = searchableThreads.first(where: {
                    $0.id == threadID
                }) {
                    let isInInbox = mailbox.inboxThreads.contains {
                        $0.id == threadID
                    }

                    MailThreadDetailView(
                        thread: thread,
                        mailbox: mailbox,
                        allowsReply: isInInbox,
                        onArchive: isInInbox
                            ? { quickSkip(thread, action: .archive) }
                            : nil,
                        onLater: isInInbox
                            ? { quickSkip(thread, action: .later) }
                            : nil,
                        onTrash: isInInbox
                            ? { quickSkip(thread, action: .trash) }
                            : nil,
                        onVisibilityChange: { isVisible in
                            hidesTabBar = isVisible || !path.isEmpty
                        }
                    )
                } else {
                    MailTabUnavailableThread(
                        message: "This message is no longer available."
                    )
                }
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
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .accessibilityHidden(true)

            TextField("Sender, subject, or message", text: $query)
                .focused($searchIsFocused)
                .font(ZenMobileType.body)
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .tint(ZenMobilePalette.interactiveInk)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("search-field")

            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") {
                    query = ""
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .frame(
                    width: ZenMobileMetrics.minimumHitTarget,
                    height: ZenMobileMetrics.minimumHitTarget
                )
                .buttonStyle(ZenQuietButtonStyle())
                .accessibilityIdentifier("search-clear")
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, query.isEmpty ? 15 : 2)
        .frame(minHeight: 48)
        .background(
            ZenMobilePalette.surface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(ZenMobilePalette.border, lineWidth: 1)
        }
    }

    private var results: [CompanionThread] {
        let normalizedQuery = query.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !normalizedQuery.isEmpty else { return [] }

        return searchableThreads.filter { thread in
            thread.sender.localizedCaseInsensitiveContains(normalizedQuery)
                || thread.subject.localizedCaseInsensitiveContains(
                    normalizedQuery
                )
                || thread.body.localizedCaseInsensitiveContains(
                    normalizedQuery
                )
        }
    }

    private var searchableThreads: [CompanionThread] {
        var seen = Set<CompanionThread.ID>()
        return (mailbox.inboxThreads + mailbox.laterThreads).filter { thread in
            seen.insert(thread.id).inserted
        }
    }

    private func quickSkip(
        _ thread: CompanionThread,
        action: SearchMailAction
    ) {
        let activeResults = results
        let successorID = nextThreadID(
            after: thread.id,
            in: activeResults
        )

        switch action {
        case .archive:
            mailbox.markDone(thread.id)
        case .later:
            mailbox.markLater(thread.id)
        case .trash:
            mailbox.markTrash(thread.id)
        }

        advancePath(to: successorID)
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

    private func advancePath(to threadID: MailThreadID?) {
        withAnimation(
            ZenMobileMotion.quick(reduceMotion: reduceMotion)
        ) {
            if let threadID, !path.isEmpty {
                path[path.index(before: path.endIndex)] = threadID
                hidesTabBar = true
            } else {
                path.removeAll()
                hidesTabBar = false
            }
        }
    }
}

private enum SearchMailAction {
    case archive
    case later
    case trash
}

private struct MailCollectionHeader: View {
    let title: String
    let count: Int?
    let detail: String

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(ZenMobileType.screenTitle)
                    .foregroundStyle(ZenMobilePalette.textPrimary)

                Text(detail)
                    .font(ZenMobileType.micro)
                    .foregroundStyle(ZenMobilePalette.textMuted)
            }

            Spacer(minLength: 8)

            if let count {
                Text(count, format: .number)
                    .font(ZenMobileType.metadata.weight(.semibold))
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 32, minHeight: 26)
                    .background(ZenMobilePalette.surface, in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(ZenMobilePalette.border, lineWidth: 1)
                    }
                    .accessibilityLabel(
                        count == 1 ? "1 message" : "\(count) messages"
                    )
            }
        }
        .padding(.horizontal, ZenMobileMetrics.screenInset)
        .frame(minHeight: 62)
        .background(ZenMobilePalette.surfaceSubtle)
    }
}

private struct MailCollectionList: View {
    let threads: [CompanionThread]
    let bottomPadding: CGFloat
    let identifierPrefix: String
    let onOpen: (CompanionThread) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(threads) { thread in
                    Button {
                        onOpen(thread)
                    } label: {
                        MailListRow(thread: thread)
                            .padding(.horizontal, ZenMobileMetrics.screenInset)
                            .padding(.vertical, 11)
                            .frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ZenQuietButtonStyle())
                    .accessibilityIdentifier(
                        "\(identifierPrefix)-\(thread.id.providerID)"
                    )

                    Divider()
                        .overlay(ZenMobilePalette.border)
                        .padding(.leading, 52)
                }
            }
            .padding(.top, 3)
            .padding(.bottom, bottomPadding)
        }
        .scrollIndicators(.hidden)
        .background(ZenMobilePalette.surface)
    }
}

private struct MailTabEmptyState: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .frame(width: 46, height: 46)
                .background(ZenMobilePalette.surface, in: Circle())
                .overlay {
                    Circle()
                        .stroke(ZenMobilePalette.border, lineWidth: 1)
                }
                .accessibilityHidden(true)

            Text(title)
                .font(ZenMobileType.control)
                .foregroundStyle(ZenMobilePalette.textPrimary)

            Text(detail)
                .font(ZenMobileType.metadata)
                .foregroundStyle(ZenMobilePalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 280)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, ZenMobileMetrics.screenInset)
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
    }
}

private struct MailTabUnavailableThread: View {
    let message: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left") {
                    dismiss()
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .frame(
                    width: ZenMobileMetrics.minimumHitTarget,
                    height: ZenMobileMetrics.minimumHitTarget
                )
                .background(ZenMobilePalette.surfaceSubtle, in: Circle())
                .overlay {
                    Circle()
                        .stroke(ZenMobilePalette.border, lineWidth: 1)
                }
                .buttonStyle(ZenQuietButtonStyle())

                Spacer()
            }
            .padding(.horizontal, ZenMobileMetrics.screenInset)
            .frame(minHeight: 58)

            MailTabEmptyState(
                symbol: "tray",
                title: "Message moved",
                detail: message
            )
        }
        .background(ZenMobilePalette.surface.ignoresSafeArea())
    }
}
