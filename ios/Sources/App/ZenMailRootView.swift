import SwiftUI
import ZenMailCore

struct ZenMailRootView: View {
    @Bindable var mailbox: MailboxStore
    @Bindable var intentRouter: AppIntentRouter

    @State private var selection: MobileTab = .inbox
    @State private var intentReply: IntentReplyPresentation?
    @State private var actionErrorMessage: String?
    @State private var showsPriorityBrief = false
    @State private var tabsHidingBar: Set<MobileTab> = []

    var body: some View {
        TabView(selection: $selection) {
            Tab(value: MobileTab.inbox) {
                InboxView(
                    mailbox: mailbox,
                    hidesTabBar: tabBarVisibilityBinding(for: .inbox),
                    onOpenPriorityBrief: {
                        showsPriorityBrief = true
                    }
                )
                .toolbarVisibility(
                    tabsHidingBar.contains(.inbox) ? .hidden : .visible,
                    for: .tabBar
                )
            } label: {
                tabLabel(for: .inbox)
            }

            Tab(value: MobileTab.later) {
                LaterView(
                    mailbox: mailbox,
                    hidesTabBar: tabBarVisibilityBinding(for: .later)
                )
                .toolbarVisibility(
                    tabsHidingBar.contains(.later) ? .hidden : .visible,
                    for: .tabBar
                )
            } label: {
                tabLabel(for: .later)
            }

            Tab(value: MobileTab.zen) {
                ZenModeView(
                    mailbox: mailbox,
                    onOpenInbox: {
                        selection = .inbox
                    }
                )
                .toolbarVisibility(.visible, for: .tabBar)
            } label: {
                tabLabel(for: .zen)
            }

            Tab(value: MobileTab.compose) {
                ComposeView(mailbox: mailbox)
                    .toolbarVisibility(.visible, for: .tabBar)
            } label: {
                tabLabel(for: .compose)
            }

            Tab(value: MobileTab.search) {
                MailSearchView(
                    mailbox: mailbox,
                    hidesTabBar: tabBarVisibilityBinding(for: .search)
                )
                .toolbarVisibility(
                    tabsHidingBar.contains(.search) ? .hidden : .visible,
                    for: .tabBar
                )
            } label: {
                tabLabel(for: .search)
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabBarMinimizeBehavior(.never)
        .background(ZenMobilePalette.canvas.ignoresSafeArea())
        .tint(ZenMobilePalette.interactiveInk)
        .fullScreenCover(item: $intentReply) { reply in
            SiriReplyPreviewView(
                recipientName: reply.thread?.sender ?? reply.request.recipient,
                recipientAddress: reply.thread?.senderEmail ?? reply.request.recipient,
                subject: reply.thread?.subject ?? "Prepared reply",
                initialDraft: reply.request.message,
                accounts: reply.sendingAccount.isEmpty
                    ? []
                    : [reply.sendingAccount],
                initialAccount: reply.sendingAccount,
                sendUnavailableReason: reply.thread == nil
                    ? "ZenMail couldn’t find a matching email in this inbox. Select the email before replying."
                    : nil,
                onCancel: {
                    intentReply = nil
                },
                onConfirmSend: { confirmation in
                    guard let thread = reply.thread,
                          thread.accountID == reply.accountID,
                          mailbox.accountID == reply.accountID,
                          confirmation.sendingAccount == reply.sendingAccount,
                          confirmation.recipientName == thread.sender,
                          confirmation.recipientAddress
                            == (thread.senderEmail ?? reply.request.recipient),
                          mailbox.inboxThreads.contains(where: {
                              $0.id == thread.id
                          })
                    else {
                        return
                    }

                    mailbox.sendReply(confirmation.body, to: thread)
                    intentReply = nil
                }
            )
        }
        .sheet(isPresented: $showsPriorityBrief) {
            NavigationStack {
                PriorityBriefView(mailbox: mailbox)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                showsPriorityBrief = false
                            }
                        }
                    }
            }
        }
        .task {
            consumeIntentDestination()
        }
        .onChange(of: intentRouter.pendingDestination) {
            consumeIntentDestination()
        }
        .onChange(of: mailbox.actionErrorMessage) { _, message in
            if selection != .compose {
                actionErrorMessage = message
            }
        }
        .alert(
            "Couldn’t update Gmail",
            isPresented: Binding(
                get: { actionErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        actionErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionErrorMessage ?? "")
        }
    }

    private func tabLabel(for tab: MobileTab) -> some View {
        Label(tab.title, systemImage: tab.symbol)
            .accessibilityIdentifier("mobile-tab-\(tab.rawValue)")
    }

    private func tabBarVisibilityBinding(
        for tab: MobileTab
    ) -> Binding<Bool> {
        Binding(
            get: {
                tabsHidingBar.contains(tab)
            },
            set: { hidesBar in
                var updatedTabs = tabsHidingBar
                if hidesBar {
                    updatedTabs.insert(tab)
                } else {
                    updatedTabs.remove(tab)
                }
                tabsHidingBar = updatedTabs
            }
        )
    }

    private func consumeIntentDestination() {
        guard let destination = intentRouter.consumePendingDestination() else {
            return
        }

        switch destination {
        case let .section(rawValue):
            if rawValue == "brief" {
                showsPriorityBrief = true
                return
            }

            if let tab = MobileTab(rawValue: rawValue) {
                selection = tab
            }

        case let .draftReply(request):
            let normalizedRecipient = request.recipient.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            let accountID = mailbox.accountID
            let thread = normalizedRecipient.isEmpty
                ? nil
                : mailbox.inboxThreads.first { thread in
                    guard thread.accountID == accountID else {
                        return false
                    }

                    return thread.sender.compare(
                        normalizedRecipient,
                        options: [.caseInsensitive, .diacriticInsensitive]
                    ) == .orderedSame
                        || thread.senderEmail?.compare(
                            normalizedRecipient,
                            options: [.caseInsensitive, .diacriticInsensitive]
                        ) == .orderedSame
                }

            let sendingAccount: String
            if accountID == .preview {
                sendingAccount = "jordan@swiftmail.example"
            } else {
                sendingAccount = accountID.rawValue.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
            }

            intentReply = IntentReplyPresentation(
                request: request,
                thread: thread,
                accountID: accountID,
                sendingAccount: sendingAccount
            )
        }
    }
}

private struct IntentReplyPresentation: Identifiable {
    let request: AppIntentRouter.DraftReplyRequest
    let thread: CompanionThread?
    let accountID: MailAccountID
    let sendingAccount: String

    var id: UUID { request.id }
}

enum MobileTab: String, CaseIterable, Hashable, Identifiable {
    case inbox
    case later
    case zen
    case compose
    case search

    var id: Self { self }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .later: "Later"
        case .zen: "Zen"
        case .compose: "Compose"
        case .search: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "house.fill"
        case .later: "clock"
        case .zen: "rectangle.stack.fill"
        case .compose: "square.and.pencil"
        case .search: "magnifyingglass"
        }
    }
}
