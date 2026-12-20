// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Notification Response Router Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func notificationPayloadParserRejectsMalformedAndCrossAccountValues() {
    let requestID = UUID()
    let valid: [AnyHashable: Any] = [
        "accountID": "account-a",
        "threadID": "thread-1",
        "requestID": requestID.uuidString,
    ]

    #expect(NotificationPayload.parse(valid, knownAccountIDs: ["account-a", "account-b"]) == NotificationPayload(
        accountID: "account-a", threadID: "thread-1", requestID: requestID
    ))
    #expect(NotificationPayload.parse(valid, knownAccountIDs: ["account-b"]) == nil)
    #expect(NotificationPayload.parse(["accountID": "account-a"], knownAccountIDs: ["account-a"]) == nil)
    #expect(NotificationPayload.parse([
        "accountID": "account-a", "threadID": "", "requestID": requestID.uuidString,
    ], knownAccountIDs: ["account-a"]) == nil)
}

@Test func notificationActionsUseExactScopeActorAndStableRequestForDedupe() async {
    let executor = NotificationRecordingExecutor()
    let router = NotificationResponseRouter(executor: executor)
    let requestID = UUID()
    let userInfo: [AnyHashable: Any] = [
        "accountID": "account-a", "threadID": "thread-1", "requestID": requestID.uuidString,
    ]

    _ = await router.handle(.archive, userInfo: userInfo, knownAccountIDs: ["account-a", "account-b"])
    _ = await router.handle(.markRead, userInfo: userInfo, knownAccountIDs: ["account-a", "account-b"])

    let calls = await executor.calls
    #expect(calls.map(\.id) == ["archiveThread", "markRead"])
    #expect(calls.allSatisfy { $0.context.requestID == requestID })
    #expect(calls.allSatisfy { $0.context.actor == .notification })
    #expect(calls.allSatisfy {
        $0.context.grantedScope == .thread(accountID: "account-a", threadID: "thread-1")
    })
}

@Test func notificationDefaultTapOpensOnlyTheExactValidatedThread() async {
    let executor = NotificationRecordingExecutor()
    let opened = NotificationOpenedThreadRecorder()
    let router = NotificationResponseRouter(executor: executor) { accountID, threadID in
        await opened.record(accountID: accountID, threadID: threadID)
    }
    let userInfo: [AnyHashable: Any] = [
        "accountID": "account-a", "threadID": "thread-1", "requestID": UUID().uuidString,
    ]

    _ = await router.handle(.open, userInfo: userInfo, knownAccountIDs: ["account-a", "account-b"])

    #expect(await opened.values.map { "\($0.0)/\($0.1)" } == ["account-a/thread-1"])
    #expect(await executor.calls.isEmpty)
}

@MainActor
@Test func notificationOpenSwitchesToTheConnectedTargetAccountBeforePresenting() async {
    let targetThread = PreviewData.threads[0]
    let engine = NotificationAccountEngine(targetThread: targetThread)
    let auth = AuthState(engine: engine, startsEngineAutomatically: false)
    await auth.refresh()
    let store = MailStore(
        engine: engine,
        operations: TestMailOperationUIOperations(engine: engine),
        visibleAccountID: "account-a"
    )

    let opened = await ZenMailNativeApp.openNotificationThread(
        accountID: "account-b",
        threadID: targetThread.id,
        auth: auth,
        store: store
    )

    #expect(opened)
    #expect(auth.activeAccountID == "account-b")
    #expect(store.visibleAccountID == "account-b")
    #expect(store.openedThreadID == targetThread.id)
}

private actor NotificationRecordingExecutor: MailOperationExecuting {
    struct Call: Sendable {
        let id: String
        let context: MailOperationContext
    }
    private(set) var calls: [Call] = []

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        calls.append(Call(id: id, context: context))
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .success(
                outputSchema: MailOperationSchema(name: id, version: 1),
                output: .mailboxMutation(disposition: .accepted)
            )
        )
    }
}

private actor NotificationOpenedThreadRecorder {
    private(set) var values: [(String, String)] = []
    func record(accountID: String, threadID: String) { values.append((accountID, threadID)) }
}

private actor NotificationAccountEngine: ZenMailEngine {
    private let storedAccounts = [
        Account(id: "account-a", email: "a@example.com", displayName: nil, avatarColor: "gray"),
        Account(id: "account-b", email: "b@example.com", displayName: nil, avatarColor: "gray"),
    ]
    private let targetThread: MailThread
    private var activeID: Account.ID? = "account-a"

    init(targetThread: MailThread) {
        self.targetThread = targetThread
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func thread(id: String, accountID: String) async throws -> MailThread? {
        accountID == "account-b" && id == targetThread.id ? targetThread : nil
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account { storedAccounts[0] }
    func accounts() async throws -> [Account] { storedAccounts }
    func activeAccountID() async throws -> String? { activeID }
    func switchAccount(id: String) async throws {
        guard storedAccounts.contains(where: { $0.id == id }) else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        activeID = id
    }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}
