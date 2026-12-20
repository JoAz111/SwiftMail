// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Operation UI Adapter Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

actor UIRecordingExecutor: MailOperationUIOperating {
    struct Call: Sendable {
        let id: String
        let input: Data
        let context: MailOperationContext
    }

    private var calls: [Call] = []
    private var approvals: [(String, UUID, String, MailOperationActor)] = []
    private var callWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        calls.append(Call(id: id, input: input, context: context))
        let ready = callWaiters.filter { calls.count >= $0.0 }
        callWaiters.removeAll { calls.count >= $0.0 }
        ready.forEach { $0.1.resume() }
        let output: MailOperationOutput
        switch id {
        case "createDraft", "updateDraft":
            output = .draft(disposition: .localSaved, syncState: .dirty)
        case "deleteDraft":
            output = .deleteDraft(disposition: .localTombstoned)
        case "searchMail":
            output = .searchMail(threads: [], nextPageToken: nil)
        case "respondToInvite":
            output = .send(actionID: "invite-send", executeAfterMilliseconds: 0, pending: false)
        default:
            output = .mailboxMutation(disposition: .accepted)
        }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .success(
                outputSchema: MailOperationSchema(name: id, version: 1),
                output: output
            )
        )
    }

    func recordedCalls() -> [Call] { calls }
    func waitForCalls(_ count: Int) async {
        if calls.count >= count { return }
        await withCheckedContinuation { callWaiters.append((count, $0)) }
    }
    func recordedApprovals() -> [(String, UUID, String, MailOperationActor)] { approvals }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        approvals.append((accountID, requestID, "deleteDraft", .user))
        return await execute(
            id: "deleteDraft",
            input: try! JSONEncoder().encode(DeleteDraftInput(schemaVersion: 1, draftID: draftID)),
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }
}

private actor BlockingUIExecutor: MailOperationUIOperating {
    struct Call: Sendable {
        let id: String
        let input: Data
        let context: MailOperationContext
    }

    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var calls: [Call] = []
    private var callWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await execute(
            id: "deleteDraft",
            input: try! JSONEncoder().encode(DeleteDraftInput(schemaVersion: 1, draftID: draftID)),
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        calls.append(Call(id: id, input: input, context: context))
        let ordinal = calls.count
        let ready = callWaiters.filter { calls.count >= $0.0 }
        callWaiters.removeAll { calls.count >= $0.0 }
        ready.forEach { $0.1.resume() }
        await withCheckedContinuation { continuations.append($0) }
        let output: MailOperationOutput
        switch id {
        case "searchMail":
            output = .searchMail(threads: [MailOperationThread(
                id: "search-\(ordinal)", sender: "Sender", senderEmail: "sender@example.com",
                subject: "Result", snippet: "", timestamp: nil, isUnread: false,
                messageCount: 1, attachmentNames: []
            )], nextPageToken: nil)
        case "createDraft", "updateDraft":
            output = .draft(disposition: .localSaved, syncState: .dirty)
        case "deleteDraft":
            output = .deleteDraft(disposition: .localTombstoned)
        default:
            output = .mailboxMutation(disposition: .accepted)
        }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .success(
                outputSchema: MailOperationSchema(name: id, version: 1),
                output: output
            )
        )
    }

    func releaseAll() {
        let waiting = continuations
        continuations.removeAll()
        waiting.forEach { $0.resume() }
    }

    func release(at index: Int) {
        continuations.remove(at: index).resume()
    }

    func recordedCalls() -> [Call] { calls }

    func waitForCalls(_ count: Int) async {
        if calls.count >= count { return }
        await withCheckedContinuation { callWaiters.append((count, $0)) }
    }
}

/// Blocks only the first operation so tests can prove that a queued successor
/// is dispatched without relying on sleeps or timeout races.
private actor FirstCallBlockingUIExecutor: MailOperationUIOperating {
    private var calls: [UIRecordingExecutor.Call] = []
    private var firstCallContinuation: CheckedContinuation<Void, Never>?
    private var firstCallWaiters: [CheckedContinuation<Void, Never>] = []

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await execute(
            id: "deleteDraft",
            input: try! JSONEncoder().encode(
                DeleteDraftInput(schemaVersion: 1, draftID: draftID)
            ),
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func execute(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        calls.append(UIRecordingExecutor.Call(id: id, input: input, context: context))
        let ordinal = calls.count
        if ordinal == 1 {
            let waiters = firstCallWaiters
            firstCallWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { firstCallContinuation = $0 }
        }
        let output: MailOperationOutput
        switch id {
        case "createDraft", "updateDraft":
            output = .draft(disposition: .localSaved, syncState: .dirty)
        case "deleteDraft":
            output = .deleteDraft(disposition: .localTombstoned)
        default:
            output = .mailboxMutation(disposition: .accepted)
        }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .success(
                outputSchema: MailOperationSchema(name: "\(id).output", version: 1),
                output: output
            )
        )
    }

    func waitForFirstCall() async {
        if !calls.isEmpty { return }
        await withCheckedContinuation { firstCallWaiters.append($0) }
    }

    func releaseFirstCall() {
        firstCallContinuation?.resume()
        firstCallContinuation = nil
    }

    func recordedCalls() -> [UIRecordingExecutor.Call] { calls }
}

actor StaticOutcomeUIExecutor: MailOperationUIOperating {
    struct Call: Sendable {
        let id: String
        let input: Data
        let context: MailOperationContext
    }
    private let outcome: MailOperationOutcome
    private var operationIDs: [String] = []
    private var calls: [Call] = []

    init(outcome: MailOperationOutcome) { self.outcome = outcome }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await execute(
            id: "deleteDraft",
            input: try! JSONEncoder().encode(DeleteDraftInput(schemaVersion: 1, draftID: draftID)),
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        operationIDs.append(id)
        calls.append(Call(id: id, input: input, context: context))
        return MailOperationEnvelope(operationID: id, requestID: context.requestID, outcome: outcome)
    }

    func recordedOperationIDs() -> [String] { operationIDs }
    func recordedCalls() -> [Call] { calls }
}

private actor GatedFailureUIExecutor: MailOperationUIOperating {
    private var continuation: CheckedContinuation<Void, Never>?
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var entered = false

    func executeDirectUserDelete(
        draftID: String, accountID: String, requestID: UUID
    ) async -> MailOperationEnvelope {
        await execute(
            id: "deleteDraft",
            input: Data(),
            context: MailOperationContext(
                accountID: accountID, requestID: requestID, actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        await withCheckedContinuation { continuation = $0 }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .failure(MailOperationFailure(code: .executionFailed, reason: "offline", field: nil))
        )
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private actor BlockingFailureUIExecutor: MailOperationUIOperating {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var callCount = 0

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await execute(
            id: "deleteDraft",
            input: Data(),
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        callCount += 1
        await withCheckedContinuation { continuations.append($0) }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .failure(.init(code: .executionFailed, reason: "offline", field: nil))
        )
    }

    func waitForCalls(_ expected: Int) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while callCount < expected, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard callCount >= expected else {
            throw MailOperationDispatchWaitError.timedOut(expected: expected, observed: callCount)
        }
    }

    func releaseAll() {
        let waiting = continuations
        continuations.removeAll()
        waiting.forEach { $0.resume() }
    }
}

private enum MailOperationDispatchWaitError: Error {
    case timedOut(expected: Int, observed: Int)
}

private actor DraftReadGate {
    private var continuation: CheckedContinuation<DraftRecord?, Never>?
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var started = false

    func read() async -> DraftRecord? {
        started = true
        startedContinuation?.resume()
        startedContinuation = nil
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startedContinuation = $0 }
    }

    func release(_ draft: DraftRecord?) {
        continuation?.resume(returning: draft)
        continuation = nil
    }
}

private final class GatedDraftReadEngine: ZenMailEngine, @unchecked Sendable {
    let gate = DraftReadGate()
    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    func draft(id: String, accountID: String) async throws -> DraftRecord? {
        await gate.read()
    }
}

private final class RestoredDraftEngine: ZenMailEngine, @unchecked Sendable {
    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { PreviewData.threads(for: mailbox) }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    func draft(id: String, accountID: String) async throws -> DraftRecord? {
        DraftRecord(
            draftID: id, mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, gmailDraftID: "gmail-draft",
            to: [], cc: [], bcc: [], subject: "Subject", bodyHTML: "Body",
            syncState: .synced, updatedAt: Date()
        )
    }
}

private actor UIAutosaveEngine: ZenMailEngine {
    private let coordinator = DraftAutosaveCoordinator(
        persistLocal: { _, _ in },
        synchronizeRemote: { _, _ in }
    )
    private var stagedSnapshots: [DraftAutosaveSnapshot] = []

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool
    ) async -> DraftAutosaveBeginResult {
        await coordinator.begin(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        )
    }

    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        stagedSnapshots.append(snapshot)
        return snapshot.request.draftID == session.key.draftID
    }

    func draft(id: String, accountID: String) async throws -> DraftRecord? { nil }

    func snapshots() -> [DraftAutosaveSnapshot] {
        stagedSnapshots
    }
}

private final class SearchIntegrationEngine: ZenMailEngine, @unchecked Sendable {
    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func searchThreads(
        query: String,
        pageToken: String?,
        limit: Int,
        accountID: String
    ) async throws -> SearchPage {
        SearchPage(
            threads: [MailThread(
                id: "integration-result",
                sender: "Search",
                senderEmail: "search@example.com",
                subject: query,
                snippet: "Authorized by the production executor",
                dateLabel: "",
                categories: [],
                avatarText: "S",
                isUnread: false,
                isStarred: true,
                bodyPreview: "",
                bodyHTML: "",
                messageCount: 1,
                attachmentNames: []
            )],
            nextPageToken: nil
        )
    }

}

final class L2MailboxUIEngine: ZenMailEngine, @unchecked Sendable {
    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        mailbox == .starred ? PreviewData.threads(for: .starred) : PreviewData.threads
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private struct UIIntegrationAuditHasher: MailOperationAuditHashing {
    func hash(domain: String, value: String) throws -> String { "integration-hash" }
}

private enum FailureAdapter: CaseIterable, Equatable {
    case archive, markRead, markUnread, snooze
    case createDraft, updateDraft, deleteDraft, search
}

private struct ExpectedExecutorFailure: Error {}

private func exactExecutorFailure<Value>(
    _ result: MailOperationAdapterResult<Value>
) throws -> MailOperationEnvelope {
    guard case .executorFailure(let envelope) = result else {
        Issue.record("adapter must preserve the exact executor failure")
        throw ExpectedExecutorFailure()
    }
    return envelope
}

private func exactSuccess<Value>(
    _ result: MailOperationAdapterResult<Value>
) throws -> (Value, MailOperationEnvelope) {
    guard case .success(let value, let envelope) = result else {
        Issue.record("adapter must preserve the complete success envelope")
        throw ExpectedExecutorFailure()
    }
    return (value, envelope)
}

private func inviteMessageForUI() throws -> MailMessage {
    let invite = try #require(ICSInviteParser().parse(Data("""
    BEGIN:VCALENDAR
    METHOD:REQUEST
    BEGIN:VEVENT
    UID:store-invite
    DTSTART:20260101T100000Z
    DTEND:20260101T110000Z
    SUMMARY:Store planning
    ORGANIZER:mailto:organizer@example.test
    END:VEVENT
    END:VCALENDAR
    """.utf8)))
    return MailMessage(
        id: "message-invite",
        threadID: "thread-invite",
        senderName: "Organizer",
        senderEmail: "organizer@example.test",
        subject: "Store planning",
        timestamp: 1,
        bodyHTML: "",
        bodyText: nil,
        gmailMessageID: "message-invite",
        calendarInvite: invite
    )
}

private func draftOperationTailCount(in store: MailStore) -> Int? {
    let mirror = Mirror(reflecting: store)
    guard let storage = mirror.children.first(where: {
        $0.label == "draftOperationTails" || $0.label == "_draftOperationTails"
    }) else { return nil }
    return Mirror(reflecting: storage.value).children.count
}

@MainActor
@Test func autosaveStagingUsesTheEngineBoundaryWithoutEnteringTheExplicitOperationTail() async throws {
    let engine = UIAutosaveEngine()
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: engine, operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    guard case .opened(let session) = await store.beginDraftAutosave(
        draftID: "draft-a",
        slot: .compose
    ) else {
        Issue.record("Expected an autosave session")
        return
    }
    let request = DraftSaveRequest(
        draftID: "draft-a",
        mode: .compose,
        threadID: nil,
        replyToRFCMessageID: nil,
        to: ["friend@example.com"],
        cc: [],
        bcc: [],
        subject: "Autosave",
        bodyHTML: "<p>Autosave</p>"
    )
    let snapshot = DraftAutosaveSnapshot(request: request, revision: 1)

    #expect(await store.stageDraftAutosave(snapshot, in: session))
    #expect(await engine.snapshots() == [snapshot])
    #expect(await executor.recordedCalls().isEmpty)
    #expect(try #require(draftOperationTailCount(in: store)) == 0)

    _ = await store.saveDraft(request).value
    #expect(await executor.recordedCalls().map(\.id) == ["createDraft"])
    #expect(try #require(draftOperationTailCount(in: store)) == 0)
}

@MainActor
@Test func archiveUIAdapterCapturesExactVisibleAccountAndRoutesThroughExecutor() async throws {
    let executor = UIRecordingExecutor()
    let requestID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    let store = MailStore(
        engine: PreviewZenMailEngine(),
        operations: executor,
        uuid: { requestID }
    )
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)

    store.archiveSelected()
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await executor.waitForCalls(1)

    let call = try #require(await executor.recordedCalls().first)
    #expect(call.id == "archiveThread")
    #expect(call.context == MailOperationContext(
        accountID: "account-a",
        requestID: requestID,
        actor: .user,
        grantedScope: .thread(accountID: "account-a", threadID: threadID)
    ))
    #expect(try JSONDecoder().decode(ThreadOperationInput.self, from: call.input)
        == ThreadOperationInput(schemaVersion: 1, threadID: threadID))
}

@MainActor
@Test func openingUnreadMailMarksItReadBeforeDispatchingTheBackgroundMutation() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let unread = try #require(store.threads.first(where: { $0.isUnread }))
    store.mailbox = .allMail

    store.open(unread)

    #expect(
        store.threads.first(where: { $0.id == unread.id })?.isUnread == false,
        "Opening unread mail must clear its unread presentation in the same frame"
    )
    for _ in 0..<10 { await Task.yield() }
    let calls = await executor.recordedCalls()
    let call = try #require(calls.first)
    #expect(calls.map(\.id) == ["markRead"])
    #expect(
        try JSONDecoder().decode(ThreadOperationInput.self, from: call.input)
            == ThreadOperationInput(schemaVersion: 1, threadID: unread.id)
    )

    store.open(unread)
    for _ in 0..<10 { await Task.yield() }
    #expect(
        await executor.recordedCalls().map(\.id) == ["markRead"],
        "Reopening an optimistically read thread must not duplicate the Gmail mutation"
    )
}

@MainActor
@Test func archiveIsRejectedOutsideInboxWithoutRemovingOrDispatchingMail() async throws {
    for mailbox in Mailbox.allCases where mailbox != .inbox {
        let executor = UIRecordingExecutor()
        let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
        store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
        await store.load(force: true)
        let threadID = try #require(store.selectedThreadID)
        let baseline = store.threads
        store.mailbox = mailbox

        let result = await store.archiveThread(id: threadID).value

        #expect(
            result == .localFailure(.unexpectedOutput),
            "Archive belongs to Inbox triage, not \(mailbox.title)"
        )
        #expect(store.threads == baseline, "A rejected archive must not optimistically remove mail")
        #expect(await executor.recordedCalls().isEmpty, "A rejected archive must not reach Gmail")
    }
}

@MainActor
@Test func allEightUIAdaptersUseTheCatalogContract() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let ids = store.threads.map(\.id)
    let readID = try #require(ids.first)

    store.markThreadRead(id: readID)
    store.markThreadUnread(id: readID)
    store.archiveThread(id: readID)
    if store.selectedThreadID != nil {
        _ = store.snoozeSelected(until: 1_800_000_000)
    }
    let draft = DraftSaveRequest(
        draftID: "draft-a",
        mode: .compose,
        threadID: nil,
        replyToRFCMessageID: nil,
        to: ["to@example.com"],
        cc: [],
        bcc: [],
        subject: "Subject",
        bodyHTML: "<p>Body</p>"
    )
    _ = await store.saveDraft(draft).value
    _ = await store.saveDraft(draft).value
    _ = await store.deleteDraft(id: draft.draftID).value
    _ = await store.runBackendSearch("needle")
    await executor.waitForCalls(8)

    let calls = await executor.recordedCalls()
    #expect(Set(calls.map(\.id)) == Set([
        "archiveThread", "markRead", "markUnread", "snoozeThread",
        "createDraft", "updateDraft", "deleteDraft", "searchMail",
    ]))
    #expect(Set(calls.map(\.context.requestID)).count == calls.count)
    #expect(calls.allSatisfy { $0.context.accountID == "account-a" && $0.context.actor == .user })

    for operationID in ["archiveThread", "markRead", "markUnread"] {
        let call = try #require(calls.first { $0.id == operationID })
        #expect(try JSONDecoder().decode(ThreadOperationInput.self, from: call.input)
            == ThreadOperationInput(schemaVersion: 1, threadID: readID))
        #expect(call.context.grantedScope
            == .thread(accountID: "account-a", threadID: readID))
    }
    let snoozeCall = try #require(calls.first { $0.id == "snoozeThread" })
    let snooze = try JSONDecoder().decode(SnoozeThreadInput.self, from: snoozeCall.input)
    #expect(snooze.schemaVersion == 1)
    #expect(snooze.until == 1_800_000_000)
    #expect(snoozeCall.context.grantedScope
        == .thread(accountID: "account-a", threadID: snooze.threadID))

    for operationID in ["createDraft", "updateDraft"] {
        let call = try #require(calls.first { $0.id == operationID })
        #expect(try JSONDecoder().decode(DraftOperationInput.self, from: call.input)
            == DraftOperationInput(
                schemaVersion: 1,
                draftID: draft.draftID,
                mode: draft.mode,
                threadID: draft.threadID,
                replyToRFCMessageID: draft.replyToRFCMessageID,
                to: draft.to,
                cc: draft.cc,
                bcc: draft.bcc,
                subject: draft.subject,
                bodyHTML: draft.bodyHTML
            ))
        #expect(call.context.grantedScope
            == .draftWrite(accountID: "account-a", draftIDs: [draft.draftID]))
    }
    let deleteCall = try #require(calls.first { $0.id == "deleteDraft" })
    #expect(try JSONDecoder().decode(DeleteDraftInput.self, from: deleteCall.input)
        == DeleteDraftInput(schemaVersion: 1, draftID: draft.draftID))
    #expect(await executor.recordedApprovals().contains { approval in
        approval.0 == "account-a"
            && approval.1 == deleteCall.context.requestID
            && approval.2 == "deleteDraft"
            && approval.3 == .user
    })
    let searchCall = try #require(calls.first { $0.id == "searchMail" })
    #expect(try JSONDecoder().decode(SearchMailInput.self, from: searchCall.input)
        == SearchMailInput(schemaVersion: 1, query: "needle", pageToken: nil, limit: 50))
    #expect(searchCall.context.grantedScope
        == .mailboxReadOnly(accountID: "account-a"))
}

@MainActor
@Test func searchUIAdapterIsAuthorizedByTheProductionExecutor() async throws {
    let persistence = try MailPersistenceController(inMemory: true)
    try persistence.upsertAccount(
        Account(
            id: "account-a",
            email: "a@example.com",
            displayName: nil,
            avatarColor: "#AAAAAA"
        ),
        makeActive: true
    )
    let engine = SearchIntegrationEngine()
    let approvals = RequestScopedMailOperationApprovalStore()
    let executor = MailOperationExecutor(
        engine: engine,
        persistence: persistence,
        approvalStore: approvals,
        auditHasher: UIIntegrationAuditHasher()
    )
    let operations = MailOperationUIRuntimeExecutor(
        executor: executor,
        approvalStore: approvals
    )
    let store = MailStore(engine: engine, operations: operations)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")

    let result = await store.runBackendSearch("needle")
    let (page, envelope) = try exactSuccess(result)

    #expect(page.threads.map(\.id) == ["integration-result"])
    #expect(page.threads.first?.isStarred == true)
    #expect(envelope.operationID == "searchMail")
}

@Test func runtimeRegistersDirectUserSendApprovalAndExactDraftScope() async throws {
    let executor = UIRecordingExecutor()
    let approvals = RequestScopedMailOperationApprovalStore()
    let runtime = MailOperationUIRuntimeExecutor(executor: executor, approvalStore: approvals)
    let requestID = UUID()
    let input = SendMailInput(
        schemaVersion: 1,
        email: OutgoingEmail(
            to: ["recipient@example.com"],
            subject: "Approved",
            bodyHTML: "<p>Once</p>",
            draftID: "draft-send"
        ),
        delaySeconds: 10
    )

    _ = await runtime.executeDirectUserSend(
        input,
        accountID: "account-a",
        requestID: requestID
    )

    let call = try #require(await executor.recordedCalls().last)
    #expect(call.id == "sendMail")
    #expect(try JSONDecoder().decode(SendMailInput.self, from: call.input) == input)
    #expect(call.context == MailOperationContext(
        accountID: "account-a",
        requestID: requestID,
        actor: .user,
        grantedScope: .draftWrite(accountID: "account-a", draftIDs: ["draft-send"])
    ))
    #expect(await approvals.consume(
        accountID: "account-a",
        requestID: requestID,
        operationID: "sendMail"
    ) == .approved)
}

@Test func runtimeRegistersDirectUserRSVPApprovalAndExactThreadScope() async throws {
    let executor = UIRecordingExecutor()
    let approvals = RequestScopedMailOperationApprovalStore()
    let runtime = MailOperationUIRuntimeExecutor(executor: executor, approvalStore: approvals)
    let requestID = UUID()
    let input = RespondToInviteInput(
        schemaVersion: 1,
        threadID: "thread-invite",
        messageID: "message-invite",
        response: .tentative
    )

    _ = await runtime.executeDirectUserInviteResponse(
        input,
        accountID: "account-a",
        requestID: requestID
    )

    let call = try #require(await executor.recordedCalls().last)
    #expect(call.id == "respondToInvite")
    #expect(try JSONDecoder().decode(RespondToInviteInput.self, from: call.input) == input)
    #expect(call.context == MailOperationContext(
        accountID: "account-a",
        requestID: requestID,
        actor: .user,
        grantedScope: .thread(accountID: "account-a", threadID: "thread-invite")
    ))
    #expect(await approvals.consume(
        accountID: "account-a",
        requestID: requestID,
        operationID: "respondToInvite"
    ) == .approved)
}

@MainActor
@Test func inviteResponseUpdatesImmediatelyAndUsesActiveAccountOperation() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let message = try inviteMessageForUI()

    let task = store.respondToInvite(message, response: .declined)

    #expect(store.calendarResponse(for: message) == .declined)
    #expect(await task.value)
    let call = try #require(await executor.recordedCalls().last)
    #expect(call.id == "respondToInvite")
    #expect(call.context.accountID == "account-a")
    #expect(call.context.grantedScope == .thread(
        accountID: "account-a",
        threadID: "thread-invite"
    ))
}

@MainActor
@Test func failedInviteResponseRollsBackOptimisticState() async throws {
    let failure = MailOperationFailure(code: .executionFailed, reason: "offline", field: nil)
    let store = MailStore(
        engine: PreviewZenMailEngine(),
        operations: StaticOutcomeUIExecutor(outcome: .failure(failure))
    )
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let message = try inviteMessageForUI()

    let task = store.respondToInvite(message, response: .accepted)

    #expect(store.calendarResponse(for: message) == .accepted)
    #expect(await task.value == false)
    #expect(store.calendarResponse(for: message) == nil)
}

@MainActor
@Test func labelMutationUpdatesImmediatelyAndUsesStableActiveAccountOperation() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.load(force: true)
    let thread = try #require(store.threads.first)
    let label = GmailLabel(id: "Label_1", name: "Receipts")
    let baselineLabelIDs = thread.labelIDs

    let task = store.setLabel(label, applied: true, threadID: thread.id)

    let optimisticLabelIDs = try #require(
        store.threads.first(where: { $0.id == thread.id })?.labelIDs
    )
    #expect(optimisticLabelIDs.count == baselineLabelIDs.count + 1)
    #expect(Set(optimisticLabelIDs) == Set(baselineLabelIDs + ["Label_1"]))
    #expect(await task.value)
    let call = try #require(await executor.recordedCalls().last)
    #expect(call.id == "applyLabel")
    #expect(try JSONDecoder().decode(LabelThreadInput.self, from: call.input)
        == LabelThreadInput(schemaVersion: 1, threadID: thread.id, labelID: "Label_1"))
    #expect(call.context.accountID == "preview")
}

@MainActor
@Test func failedLabelMutationRollsBackOnlyItsOptimisticChange() async throws {
    let failure = MailOperationFailure(code: .executionFailed, reason: "offline", field: nil)
    let store = MailStore(
        engine: PreviewZenMailEngine(),
        operations: StaticOutcomeUIExecutor(outcome: .failure(failure))
    )
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.load(force: true)
    let thread = try #require(store.threads.first)
    let label = GmailLabel(id: "Label_1", name: "Receipts")
    let baselineLabelIDs = thread.labelIDs

    let task = store.setLabel(label, applied: true, threadID: thread.id)

    let optimisticLabelIDs = try #require(store.threads.first?.labelIDs)
    #expect(optimisticLabelIDs.count == baselineLabelIDs.count + 1)
    #expect(Set(optimisticLabelIDs) == Set(baselineLabelIDs + ["Label_1"]))
    #expect(await task.value == false)
    #expect(store.threads.first?.labelIDs == baselineLabelIDs)
}

@MainActor
@Test func userLabelsCachePerVisibleAccountAndClearSynchronouslyOnSwitch() async {
    let suiteName = "UserLabelCacheTests.\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suiteName)!
    defer { preferences.removePersistentDomain(forName: suiteName) }
    let store = MailStore(
        engine: PreviewZenMailEngine(),
        operations: UIRecordingExecutor(),
        preferences: preferences
    )
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")

    await store.loadLabels()

    #expect(store.userLabels.count == 9)
    #expect(store.userLabels.first == GmailLabel(
        id: "Label_Projects",
        name: "Projects",
        colorHex: "#efa093",
        unreadThreadCount: 3
    ))
    #expect(store.userLabels.last == GmailLabel(
        id: "Label_Calendar",
        name: "Calendar",
        colorHex: "#98d7e4",
        unreadThreadCount: 0
    ))
    store.handleActiveAccountChange(id: nil, email: nil)
    #expect(store.userLabels.isEmpty)
}

@MainActor
@Test func loadingLabelsRebuildsAlreadyPublishedThreadLabelPills() async throws {
    let store = MailStore(engine: PreviewZenMailEngine(), operations: UIRecordingExecutor())
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    store.threads = [PreviewData.htmlStressThreads[0]]

    let before = try #require(store.threadListProjection.allRows.sections.first?.rows.first)
    #expect(before.userLabelPills.isEmpty)

    await store.loadLabels()

    let after = try #require(store.threadListProjection.allRows.sections.first?.rows.first)
    #expect(after.userLabelPills.map(\.name) == ["Newsletters"])
    #expect(after.userLabelPills.first?.colorHex == "#f2c960")
}

@MainActor
@Test func labelCreationIsImmediateAndDisplayOrderSurvivesStoreRecreation() async throws {
    let suiteName = "LabelManagementTests.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suiteName))
    defer { preferences.removePersistentDomain(forName: suiteName) }
    let engine = PreviewZenMailEngine()
    let store = MailStore(
        engine: engine,
        operations: UIRecordingExecutor(),
        preferences: preferences
    )
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.loadLabels()

    let createTask = store.createLabel(name: "Launch", pastel: LabelPastel.choices[0])

    #expect(store.userLabels.last?.name == "Launch")
    #expect(store.pendingLabelIDs.contains(store.userLabels.last?.id ?? ""))
    let created = try #require(await createTask.value)
    #expect(store.pendingLabelIDs.isEmpty)
    #expect(store.userLabels.last == created)

    store.moveLabel(created, by: -100)
    #expect(store.userLabels.first?.id == created.id)

    let restored = MailStore(
        engine: engine,
        operations: UIRecordingExecutor(),
        preferences: preferences
    )
    restored.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await restored.loadLabels()
    #expect(restored.userLabels.first?.id == created.id)
}

@MainActor
@Test func changingLabelColorPublishesThePastelBeforeRemoteCompletion() async throws {
    let store = MailStore(engine: PreviewZenMailEngine(), operations: UIRecordingExecutor())
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.loadLabels()
    let label = try #require(store.userLabels.first)
    let pastel = LabelPastel.choices[5]

    let task = store.setLabelColor(label, pastel: pastel)

    #expect(store.userLabels.first?.colorHex == pastel.backgroundHex)
    #expect(await task.value)
    #expect(store.userLabels.first?.colorHex == pastel.backgroundHex)
}

@MainActor
@Test func deletingAUserLabelRemovesItImmediatelyAndKeepsTheEmails() async throws {
    let store = MailStore(engine: PreviewZenMailEngine(), operations: UIRecordingExecutor())
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.load(force: true)
    await store.loadLabels()
    let label = try #require(store.userLabels.first)
    let originalThreadCount = store.threads.count

    let task = store.deleteLabel(label)

    #expect(!store.userLabels.contains(where: { $0.id == label.id }))
    #expect(store.pendingLabelIDs.contains(label.id))
    #expect(await task.value)
    #expect(!store.pendingLabelIDs.contains(label.id))
    #expect(store.threads.count == originalThreadCount)
}

@MainActor
@Test func draggingAUserLabelPersistsTheSharedSidebarAndPickerOrder() async throws {
    let suiteName = "LabelDragOrderTests.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suiteName))
    defer { preferences.removePersistentDomain(forName: suiteName) }
    let engine = PreviewZenMailEngine()
    let store = MailStore(
        engine: engine,
        operations: UIRecordingExecutor(),
        preferences: preferences
    )
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.loadLabels()

    store.moveLabel(id: "Label_Projects", to: "Label_Legal")

    #expect(Array(store.userLabels.map(\.id).prefix(4)) == [
        "Label_Receipts",
        "Label_UserFeedback",
        "Label_Legal",
        "Label_Projects",
    ])

    let restored = MailStore(
        engine: engine,
        operations: UIRecordingExecutor(),
        preferences: preferences
    )
    restored.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await restored.loadLabels()
    #expect(
        Array(restored.userLabels.map(\.id).prefix(4))
            == Array(store.userLabels.map(\.id).prefix(4))
    )
}

@Test func offeredLabelPastelsAreAllAcceptedGmailColors() {
    let gmailPastels = Set([
        "#e66550", "#f2b2a8", "#cc3a21", "#f7a7c0", "#fbd3e0", "#e07798",
        "#eaa041", "#ffbc6b", "#ffc8af", "#d5ae49", "#f2c960", "#fbe983",
        "#44b984", "#3dc789", "#68dfa9", "#b3efd3", "#0b804b", "#2da2bb",
        "#98d7e4", "#3c78d8", "#6d9eeb", "#b6cff5", "#285bac", "#999999",
        "#8e63ce", "#b694e8", "#e3d7ff", "#653e9b", "#b65775", "#c2c2c2",
    ])
    #expect(Set(LabelPastel.choices.map(\.backgroundHex)) == gmailPastels)
    #expect(LabelPastel.choices.count == 30)
    #expect(LabelPastel.choices.allSatisfy { $0.textHex == "#000000" })
}

@Test func newLabelColorUsesAnUnoccupiedPaletteChoiceBeforeRepeating() {
    let occupied = LabelPastel.choices.prefix(8).enumerated().map { index, pastel in
        GmailLabel(
            id: "label-\(index)",
            name: "Label \(index)",
            colorHex: pastel.backgroundHex
        )
    }
    let selected = LabelPastel.leastUsed(in: occupied)
    #expect(!occupied.compactMap(\.colorHex).contains(selected.backgroundHex))
}

@Test func reservedInternalLabelsAreExcludedFromEveryUserLabelSurface() {
    let labels = [
        GmailLabel(id: "visible", name: "Projects"),
        GmailLabel(id: "denied", name: "ZenMail/Denied"),
        GmailLabel(id: "snoozed", name: " zenmail/Snoozed "),
        GmailLabel(id: "similar", name: "ZenMailer"),
    ]
    #expect(UserLabelVisibility.visibleLabels(labels).map(\.id) == ["visible", "similar"])
    #expect(!UserLabelVisibility.isVisibleName("ZENMAIL/Internal"))
}

@MainActor
@Test func previewRuntimeProvidesAnExplicitExecutorBesideItsEngine() async throws {
    let runtime = try EngineSelection.makeRuntime(
        environment: ["ZENMAIL_ENGINE": "preview"],
        isDebug: true
    )
    #expect(runtime.engine is PreviewZenMailEngine)
    let requestID = UUID()
    let envelope = await runtime.executor.execute(
        id: "archiveThread",
        input: try JSONEncoder().encode(ThreadOperationInput(schemaVersion: 1, threadID: "thread-a")),
        context: MailOperationContext(
            accountID: "account-a",
            requestID: requestID,
            actor: .user,
            grantedScope: .thread(accountID: "account-a", threadID: "thread-a")
        )
    )
    #expect(envelope.operationID == "archiveThread")
    #expect(envelope.requestID == requestID)
    #expect((runtime.executor as AnyObject) !== (runtime.uiOperations as AnyObject))
    #expect((runtime.executor as? any MailOperationUIOperating) == nil)

    let store = MailStore(engine: runtime.engine, operations: runtime.uiOperations)
    store.handleActiveAccountChange(id: "preview", email: "preview@swiftmail.example")
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)
    guard case .success(.accepted, let readEnvelope) = await store.markThreadRead(id: threadID).value else {
        Issue.record("typed success must retain its complete envelope")
        return
    }
    #expect(readEnvelope.operationID == "markRead")
    #expect(try exactSuccess(await store.markThreadUnread(id: threadID).value).0 == .accepted)
    #expect(try exactSuccess(await store.archiveThread(id: threadID).value).0 == .accepted)
    #expect(try exactSuccess(await store.snoozeSelected(until: 1_800_000_000).value).0 == .accepted)
    let draft = DraftSaveRequest(
        draftID: "preview-draft", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [], subject: "", bodyHTML: ""
    )
    #expect(try exactSuccess(await store.saveDraft(draft).value).0 == MailOperationDraftResult(
        disposition: .localSaved, syncState: .dirty))
    #expect(try exactSuccess(await store.saveDraft(draft).value).0 == MailOperationDraftResult(
        disposition: .localSaved, syncState: .dirty))
    #expect(try exactSuccess(await store.deleteDraft(id: draft.draftID).value).0 == .localTombstoned)
    #expect(try exactSuccess(await store.runBackendSearch("preview")).0 == SearchPage(
        threads: [], nextPageToken: nil))
}

@Test func nativeRuntimeUsesInjectedPersistenceAndConstructionFailurePropagates() throws {
    let persistence = try MailPersistenceController(inMemory: true)
    var observedPersistence: ObjectIdentifier?
    let runtime = EngineSelection.makeNativeRuntime(
        persistence: persistence,
        onPersistenceUsed: { observedPersistence = $0 }
    )
    #expect(observedPersistence == ObjectIdentifier(persistence))
    #expect((runtime.executor as AnyObject) !== (runtime.uiOperations as AnyObject))
    #expect((runtime.executor as? any MailOperationUIOperating) == nil)

    struct ConstructionFailure: Error {}
    #expect(throws: ConstructionFailure.self) {
        _ = try EngineSelection.makeRuntime(
            environment: [:],
            isDebug: false,
            native: { throw ConstructionFailure() }
        )
    }
}

@Test func composeAndReplyDraftCallersUseOnlyMailStoreAdapters() throws {
    let testsURL = URL(fileURLWithPath: #filePath)
    let sourceRoot = testsURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Views")
    for name in ["Overlays.swift", "ReadingPaneView.swift"] {
        let source = try String(contentsOf: sourceRoot.appendingPathComponent(name), encoding: .utf8)
        #expect(!source.contains("ZenMailNativeApp.engine.saveDraft"))
        #expect(!source.contains("ZenMailNativeApp.engine.deleteDraft"))
        #expect(!source.contains("ZenMailNativeApp.engine.draft"))
    }
}

@Test func deleteApprovalIsExactUserScopedAndOneUse() async {
    let store = RequestScopedMailOperationApprovalStore()
    let requestID = UUID()
    await store.registerUserDelete(
        accountID: "account-a",
        requestID: requestID,
        operationID: "deleteDraft",
        actor: .appIntent
    )
    #expect(await store.consume(
        accountID: "account-a", requestID: requestID, operationID: "deleteDraft") == .missing)

    await store.registerUserDelete(
        accountID: "account-a",
        requestID: requestID,
        operationID: "deleteDraft",
        actor: .user
    )
    #expect(await store.consume(
        accountID: "account-b", requestID: requestID, operationID: "deleteDraft") == .missing)
    #expect(await store.consume(
        accountID: "account-a", requestID: UUID(), operationID: "deleteDraft") == .missing)
    #expect(await store.consume(
        accountID: "account-a", requestID: requestID, operationID: "archiveThread") == .missing)
    #expect(await store.consume(
        accountID: "account-a", requestID: requestID, operationID: "deleteDraft") == .approved)
    #expect(await store.consume(
        accountID: "account-a", requestID: requestID, operationID: "deleteDraft") == .consumed)
}

@Test func pendingDeleteApprovalsAreBoundedAndEvictFailClosed() async {
    let store = RequestScopedMailOperationApprovalStore()
    var requestIDs: [UUID] = []
    for _ in 0...1_024 {
        let requestID = UUID()
        requestIDs.append(requestID)
        await store.registerUserDelete(
            accountID: "account-a",
            requestID: requestID,
            operationID: "deleteDraft",
            actor: .user
        )
    }
    #expect(await store.consume(
        accountID: "account-a", requestID: requestIDs[0], operationID: "deleteDraft") == .missing)
    #expect(await store.consume(
        accountID: "account-a", requestID: requestIDs[1_024], operationID: "deleteDraft") == .approved)

    let consumedStore = RequestScopedMailOperationApprovalStore()
    for requestID in requestIDs {
        await consumedStore.registerUserDelete(
            accountID: "account-a",
            requestID: requestID,
            operationID: "deleteDraft",
            actor: .user
        )
        #expect(await consumedStore.consume(
            accountID: "account-a", requestID: requestID, operationID: "deleteDraft") == .approved)
    }
    #expect(await consumedStore.consume(
        accountID: "account-a", requestID: requestIDs[0], operationID: "deleteDraft") == .missing)
    #expect(await consumedStore.consume(
        accountID: "account-a", requestID: requestIDs[1_024], operationID: "deleteDraft") == .consumed)
}

@MainActor
@Test func trashFailureRestoresTheExactOptimisticallyRemovedRow() async throws {
    let failure = MailOperationFailure(code: .executionFailed, reason: "offline", field: nil)
    let executor = StaticOutcomeUIExecutor(outcome: .failure(failure))
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let originalThreads = store.threads
    let originalSelection = try #require(store.selectedThreadID)

    let task = store.trashSelected()
    #expect(!store.threads.contains { $0.id == originalSelection })
    let result = await task.value

    #expect(store.threads == originalThreads)
    #expect(store.selectedThreadID == originalSelection)
    guard case .executorFailure(let envelope) = result else {
        Issue.record("trash failure must retain the executor envelope")
        return
    }
    #expect(envelope.outcome == .failure(failure))
}

@MainActor
@Test func allFourL2MailboxAdaptersUseStableExplicitAccountOperations() async throws {
    let cases: [(Mailbox, String, (MailStore, String) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never>)] = [
        (.inbox, "trashThread", { $0.trashThread(id: $1) }),
        (.trash, "untrashThread", { $0.untrashThread(id: $1) }),
        (.inbox, "markSpam", { $0.markSpamThread(id: $1) }),
        (.spam, "unmarkSpam", { $0.unmarkSpamThread(id: $1) }),
    ]

    for (mailbox, operationID, invoke) in cases {
        let executor = UIRecordingExecutor()
        let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
        store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
        store.selectMailbox(mailbox)
        await store.load(force: true)
        let threadID = try #require(store.selectedThreadID)

        _ = await invoke(store, threadID).value

        let call = try #require(await executor.recordedCalls().first)
        #expect(call.id == operationID)
        #expect(call.context.accountID == "account-a")
        #expect(call.context.grantedScope == .thread(accountID: "account-a", threadID: threadID))
        #expect(try JSONDecoder().decode(ThreadOperationInput.self, from: call.input).threadID == threadID)
    }
}

@MainActor
@Test func starringUpdatesImmediatelyAndUsesTheVisibleAccountOperation() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)
    #expect(store.selectedThread?.isStarred == false)

    let task = store.toggleStarred(threadID: threadID)
    #expect(store.selectedThread?.isStarred == true)
    _ = await task.value

    let call = try #require(await executor.recordedCalls().first)
    #expect(call.id == "starThread")
    #expect(call.context.accountID == "account-a")
    #expect(call.context.grantedScope == .thread(accountID: "account-a", threadID: threadID))
    #expect(try JSONDecoder().decode(ThreadOperationInput.self, from: call.input).threadID == threadID)
}

@MainActor
@Test func failedStarringRestoresThePreviousState() async throws {
    let failure = MailOperationFailure(code: .executionFailed, reason: "offline", field: nil)
    let store = MailStore(
        engine: L2MailboxUIEngine(),
        operations: StaticOutcomeUIExecutor(outcome: .failure(failure))
    )
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)

    let result = await store.toggleStarred(threadID: threadID).value

    #expect(store.selectedThread?.isStarred == false)
    guard case .executorFailure(let envelope) = result else {
        Issue.record("starring failure must retain the executor envelope")
        return
    }
    #expect(envelope.outcome == .failure(failure))
}

@MainActor
@Test func unstarFromStarredMailboxRemovesImmediatelyAndRestoresOnFailure() async throws {
    let executor = GatedFailureUIExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    store.selectMailbox(.starred)
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)
    #expect(store.selectedThread?.isStarred == true)

    let task = store.toggleStarred(threadID: threadID)
    #expect(store.threads.isEmpty)
    await executor.waitUntilEntered()
    await executor.release()
    _ = await task.value

    #expect(store.threads.map(\.id) == [threadID])
    #expect(store.selectedThread?.isStarred == true)
}

@MainActor
@Test func starringKeepsAnAlreadyLoadedStarredCacheInstantlyCoherent() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    store.selectMailbox(.starred)
    await store.load(force: true)
    let alreadyStarredID = try #require(store.threads.first?.id)
    #expect(store.threads.map(\.id) == [alreadyStarredID])

    store.selectMailbox(.inbox)
    await store.load(force: true)
    let newlyStarredID = try #require(store.threads.dropFirst().first?.id)
    _ = store.toggleStarred(threadID: newlyStarredID)
    store.selectMailbox(.starred)

    #expect(Set(store.threads.map(\.id)) == [alreadyStarredID, newlyStarredID])
}

@MainActor
@Test func punctuationActionsDoNotRemoveRowsAlreadyInTrashOrSpam() async throws {
    let cases: [(Mailbox, (MailStore) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never>)] = [
        (Mailbox.trash, { (store: MailStore) in store.trashSelected() }),
        (Mailbox.spam, { (store: MailStore) in store.markSpamSelected() }),
        (Mailbox.trash, { (store: MailStore) in store.markSpamSelected() }),
    ]
    for (mailbox, invoke) in cases {
        let executor = UIRecordingExecutor()
        let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
        store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
        store.selectMailbox(mailbox)
        await store.load(force: true)
        let original = store.threads

        #expect(await invoke(store).value == .localFailure(.unexpectedOutput))
        #expect(store.threads == original)
        #expect(await executor.recordedCalls().isEmpty)
    }
}

@MainActor
@Test func failedOptimisticMoveDoesNotClobberNavigationAndRestoresReply() async throws {
    let executor = GatedFailureUIExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let originalID = try #require(store.threads.first(where: { !$0.isUnread })?.id)
    store.selectedThreadID = originalID
    store.openSelectedThread()
    store.showReplyCard(mode: .reply)

    let task = store.trashSelected()
    await executor.waitUntilEntered()
    // Explicitly reopen the auto-selected successor. Its ids are identical to
    // the post-removal state, so rollback needs a navigation revision—not an
    // id comparison—to know the user deliberately moved on.
    store.openSelectedThread()
    let userSelection = store.selectedThreadID
    let userOpenedThread = store.openedThreadID
    await executor.release()
    _ = await task.value

    #expect(store.selectedThreadID == userSelection)
    #expect(store.threads.contains { $0.id == originalID })
    #expect(store.openedThreadID == userOpenedThread)
    #expect(!store.isReplyCardVisible)

    let replyExecutor = GatedFailureUIExecutor()
    let replyStore = MailStore(engine: L2MailboxUIEngine(), operations: replyExecutor)
    replyStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await replyStore.load(force: true)
    let replyThreadID = try #require(replyStore.threads.first(where: { !$0.isUnread })?.id)
    replyStore.selectedThreadID = replyThreadID
    replyStore.openSelectedThread()
    replyStore.showReplyCard(mode: .reply)
    let replyTask = replyStore.trashSelected()
    await replyExecutor.waitUntilEntered()
    await replyExecutor.release()
    _ = await replyTask.value
    #expect(replyStore.openedThreadID == replyThreadID)
    #expect(replyStore.replyMode == .reply)
    #expect(replyStore.isReplyCardVisible)
}

@MainActor
@Test func failedOptimisticRemovalRepairsItsOriginalMailboxOffscreen() async throws {
    let executor = GatedFailureUIExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let originalIDs = store.threads.map(\.id)

    let removal = store.trashSelected()
    await executor.waitUntilEntered()
    store.selectMailbox(.sent)
    await executor.release()
    _ = await removal.value

    #expect(store.mailbox == .sent)
    store.selectMailbox(.inbox)
    #expect(
        store.threads.map(\.id) == originalIDs,
        "A rejected action must repair its owning cache even after the user navigates away"
    )
}

@MainActor
@Test func twoFailedReadMutationsSettleBackToTheirSharedBaseline() async throws {
    for baselineUnread in [true, false] {
        let executor = BlockingFailureUIExecutor()
        let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
        store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
        await store.load(force: true)
        let thread = try #require(store.threads.first(where: { $0.isUnread == baselineUnread }))

        let first = baselineUnread
            ? store.markThreadRead(id: thread.id)
            : store.markThreadUnread(id: thread.id)
        let second = baselineUnread
            ? store.markThreadUnread(id: thread.id)
            : store.markThreadRead(id: thread.id)
        try await executor.waitForCalls(1)
        await executor.releaseAll()
        _ = await first.value
        try await executor.waitForCalls(2)
        await executor.releaseAll()
        _ = await second.value

        #expect(
            store.threads.first(where: { $0.id == thread.id })?.isUnread == baselineUnread,
            "If every overlapping toggle fails, presentation must return to the pre-chain state"
        )
    }
}

@MainActor
@Test func twoFailedStarMutationsSettleBackToTheirSharedBaseline() async throws {
    let executor = BlockingFailureUIExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)
    let baseline = try #require(store.threads.first(where: { $0.id == threadID })).isStarred

    let first = store.toggleStarred(threadID: threadID)
    let second = store.toggleStarred(threadID: threadID)
    try await executor.waitForCalls(1)
    await executor.releaseAll()
    _ = await first.value
    try await executor.waitForCalls(2)
    await executor.releaseAll()
    _ = await second.value

    #expect(
        store.threads.first(where: { $0.id == threadID })?.isStarred == baseline,
        "Two rejected inverse star transitions must restore the value before the burst"
    )
}

@MainActor
@Test func twoFailedLabelMutationsSettleBackToTheirSharedBaseline() async throws {
    let executor = BlockingFailureUIExecutor()
    let store = MailStore(engine: L2MailboxUIEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let threadID = try #require(store.selectedThreadID)
    let label = GmailLabel(id: "Label_1", name: "Receipts")
    let baseline = store.isLabelApplied(label, to: threadID)

    let first = store.setLabel(label, applied: !baseline, threadID: threadID)
    let second = store.setLabel(label, applied: baseline, threadID: threadID)
    try await executor.waitForCalls(1)
    await executor.releaseAll()
    _ = await first.value
    try await executor.waitForCalls(2)
    await executor.releaseAll()
    _ = await second.value

    #expect(
        store.isLabelApplied(label, to: threadID) == baseline,
        "Two rejected inverse label transitions must restore the value before the burst"
    )
}

@MainActor
@Test func tutorialActionsNeverReachTheInjectedExecutor() async {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    store.startTutorial()
    store.archiveSelected()
    store.tutorialAddIncomingEmail()
    _ = store.snoozeSelected(until: 1_800_000_000)
    _ = await store.saveDraft(DraftSaveRequest(
        draftID: "tutorial-draft",
        mode: .compose,
        threadID: nil,
        replyToRFCMessageID: nil,
        to: [], cc: [], bcc: [], subject: "", bodyHTML: ""
    )).value
    _ = await store.deleteDraft(id: "tutorial-draft").value
    #expect(await executor.recordedCalls().isEmpty)
}

@MainActor
@Test func mailboxPresentationMutatesBeforeBlockedExecutorReturns() async throws {
    let executor = BlockingUIExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    await store.load(force: true)
    let firstID = try #require(store.selectedThreadID)
    let initialCount = store.threads.count

    let read = store.markThreadRead(id: firstID)
    #expect(store.threads.first { $0.id == firstID }?.isUnread == false)
    let unread = store.markThreadUnread(id: firstID)
    #expect(store.threads.first { $0.id == firstID }?.isUnread == true)
    let archive = store.archiveThread(id: firstID)
    #expect(store.threads.count == initialCount - 1)
    let snoozedID = try #require(store.selectedThreadID)
    let snooze = store.snoozeSelected(until: 1_800_000_000)
    #expect(!store.threads.contains { $0.id == snoozedID })

    // Read/unread for one thread are deliberately submitted in order, so the
    // inverse request cannot enter the executor until the first settles.
    // Archive and snooze remain independent and reach it immediately.
    await executor.waitForCalls(3)
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    #expect(await executor.recordedCalls().allSatisfy { $0.context.accountID == "account-a" })
    await executor.releaseAll()
    #expect(await read.value == .localFailure(.staleAccount))
    #expect(await archive.value == .localFailure(.staleAccount))
    #expect(await snooze.value == .localFailure(.staleAccount))
    await executor.waitForCalls(4)
    #expect(await executor.recordedCalls().allSatisfy { $0.context.accountID == "account-a" })
    await executor.releaseAll()
    #expect(await unread.value == .localFailure(.staleAccount))
}

@MainActor
@Test func stableFailuresRoundTripWithoutAdvancingDraftState() async throws {
    let codes: [MailOperationFailureCode] = [
        .unsupportedOperation, .invalidInput, .unauthorized, .approvalRequired,
        .approvalDenied, .idempotencyConflict, .operationInProgress,
        .resultNotReplayable, .accountNotFound, .resourceNotFound, .cancelled,
        .executionFailed,
    ]
    let request = DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Body</p>"
    )
    for code in codes {
        let failure = MailOperationFailure(code: code, reason: "reason", field: "field")
        let executor = StaticOutcomeUIExecutor(outcome: .failure(failure))
        let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
        store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
        let first = await store.saveDraft(request).value
        guard case .executorFailure(let envelope) = first else {
            Issue.record("executor failure must remain exact")
            continue
        }
        let encoded = try JSONEncoder().encode(envelope)
        #expect(try JSONDecoder().decode(MailOperationEnvelope.self, from: encoded) == envelope)
        #expect(envelope.outcome == .failure(failure))
        _ = await store.saveDraft(request).value
        #expect(await executor.recordedOperationIDs() == ["createDraft", "createDraft"])
    }
}

@MainActor
@Test func mismatchedSearchSuccessTagCannotReplacePresentationResults() async {
    let executor = StaticOutcomeUIExecutor(outcome: .success(
        outputSchema: MailOperationSchema(name: "archiveThread.output", version: 1),
        output: .mailboxMutation(disposition: .accepted)
    ))
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    _ = await store.runBackendSearch("needle")
    #expect(store.searchResults(for: "needle") == nil)
}

@MainActor
@Test func lateSearchCompletionFailsAsStaleAfterVisibleAccountSwitch() async {
    let executor = BlockingUIExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    async let result = store.runBackendSearch("needle")
    await executor.waitForCalls(1)
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await executor.releaseAll()

    #expect(await result == .localFailure(.staleAccount))
    #expect(store.searchResults(for: "needle") == nil)
}

@MainActor
@Test func lateDraftWriteAndDeleteFailAsStaleAfterVisibleAccountSwitch() async {
    let draft = DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Body</p>"
    )

    let saveExecutor = BlockingUIExecutor()
    let saveStore = MailStore(engine: PreviewZenMailEngine(), operations: saveExecutor)
    saveStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let saveResult = saveStore.saveDraft(draft)
    await saveExecutor.waitForCalls(1)
    saveStore.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await saveExecutor.releaseAll()
    #expect(await saveResult.value == .localFailure(.staleAccount))

    let deleteExecutor = BlockingUIExecutor()
    let deleteStore = MailStore(engine: PreviewZenMailEngine(), operations: deleteExecutor)
    deleteStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let deleteResult = deleteStore.deleteDraft(id: "draft-a")
    await deleteExecutor.waitForCalls(1)
    deleteStore.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await deleteExecutor.releaseAll()
    #expect(await deleteResult.value == .localFailure(.staleAccount))
}

@MainActor
@Test func lateDraftRestoreCannotApplyAcrossVisibleAccountSwitch() async {
    let engine = GatedDraftReadEngine()
    let operations = UIRecordingExecutor()
    let store = MailStore(engine: engine, operations: operations)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    async let result = store.restoreDraft(id: "draft-a")
    await engine.gate.waitUntilStarted()
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await engine.gate.release(DraftRecord(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, gmailDraftID: nil,
        to: [], cc: [], bcc: [], subject: "Subject", bodyHTML: "Body",
        syncState: .synced, updatedAt: Date()
    ))
    #expect(await result == .localFailure(.staleAccount))
}

@MainActor
@Test func olderOverlappingSearchForSameQueryCannotWin() async throws {
    let executor = BlockingUIExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    async let older = store.runBackendSearch("same")
    await executor.waitForCalls(1)
    async let newer = store.runBackendSearch("same")
    await executor.waitForCalls(2)

    await executor.release(at: 1)
    #expect(try exactSuccess(await newer).0 == SearchPage(
        threads: [MailThread(
            id: "search-2", sender: "Sender", senderEmail: "sender@example.com",
            subject: "Result", snippet: "", dateLabel: "", categories: [],
            avatarText: "S", isUnread: false, bodyPreview: "", bodyHTML: "",
            messageCount: 1, attachmentNames: []
        )],
        nextPageToken: nil
    ))
    await executor.release(at: 0)
    #expect(await older == .localFailure(.staleRequest))
    #expect(store.searchResults(for: "same")?.map(\.id) == ["search-2"])
}

@MainActor
@Test func missingAccountAndEmptyResourcesFailBeforeMutationOrExecution() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    await store.load(force: true)
    let initialIDs = store.threads.map(\.id)
    let selectedID = try #require(store.selectedThreadID)

    #expect(await store.archiveSelected().value == .localFailure(.missingAccount))
    #expect(await store.markThreadRead(id: selectedID).value == .localFailure(.missingAccount))
    #expect(await store.markThreadUnread(id: selectedID).value == .localFailure(.missingAccount))
    #expect(await store.snoozeSelected(until: 1_800_000_000).value == .localFailure(.missingAccount))
    #expect(await store.saveDraft(DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [], subject: "", bodyHTML: ""
    )).value == .localFailure(.missingAccount))
    #expect(await store.deleteDraft(id: "draft-a").value == .localFailure(.missingAccount))
    #expect(await store.restoreDraft(id: "draft-a") == .localFailure(.missingAccount))
    #expect(await store.runBackendSearch("needle") == .localFailure(.missingAccount))
    #expect(store.threads.map(\.id) == initialIDs)
    #expect(await executor.recordedCalls().isEmpty)

    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    #expect(await store.archiveThread(id: "").value == .localFailure(.emptyResource))
    #expect(await store.markThreadRead(id: "").value == .localFailure(.emptyResource))
    #expect(await store.markThreadUnread(id: "").value == .localFailure(.emptyResource))
    #expect(await store.saveDraft(DraftSaveRequest(
        draftID: "", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [], subject: "", bodyHTML: ""
    )).value == .localFailure(.emptyResource))
    #expect(await store.deleteDraft(id: "").value == .localFailure(.emptyResource))
    #expect(await store.restoreDraft(id: "") == .localFailure(.emptyResource))
    #expect(await store.runBackendSearch("") == .localFailure(.emptyResource))
    #expect(await executor.recordedCalls().isEmpty)
}

@MainActor
@Test func typedAdaptersAcceptEveryMatchingSuccessDisposition() async throws {
    let mailboxAdapters: [FailureAdapter] = [.archive, .markRead, .markUnread, .snooze]
    for disposition in [
        MailOperationMailboxDisposition.accepted, .completed, .alreadyInDesiredState,
    ] {
        for adapter in mailboxAdapters {
            let outcome = MailOperationOutcome.success(
                outputSchema: MailOperationSchema(name: "mailbox.output", version: 7),
                output: .mailboxMutation(disposition: disposition)
            )
            let executor = StaticOutcomeUIExecutor(outcome: outcome)
            let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
            store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
            await store.load(force: true)
            let threadID = try #require(store.selectedThreadID)
            let result: MailOperationAdapterResult<MailOperationMailboxDisposition>
            switch adapter {
            case .archive:
                result = await store.archiveSelected().value
            case .markRead:
                result = await store.markThreadRead(id: threadID).value
            case .markUnread:
                result = await store.markThreadUnread(id: threadID).value
            case .snooze:
                result = await store.snoozeSelected(until: 1_800_000_000).value
            default:
                Issue.record("mailbox success matrix contains a non-mailbox adapter")
                continue
            }
            let (value, uiEnvelope) = try exactSuccess(result)
            let call = try #require(await executor.recordedCalls().first)
            let directEnvelope = await executor.execute(
                id: call.id, input: call.input, context: call.context)
            #expect(value == disposition)
            #expect(uiEnvelope == directEnvelope)
            #expect(uiEnvelope.outcome == outcome)
        }
    }

    for disposition in [
        MailOperationDraftDisposition.localSaved,
        .remoteSynced,
        .reconciliationRequired,
    ] {
        for syncState in [
            MailOperationDraftSyncState.dirty,
            .creating,
            .createUncertain,
            .synced,
            .deletePending,
            .tombstoned,
        ] {
            for isUpdate in [false, true] {
                let outcome = MailOperationOutcome.success(
                    outputSchema: MailOperationSchema(name: "draft.output", version: 7),
                    output: .draft(disposition: disposition, syncState: syncState)
                )
                let executor = StaticOutcomeUIExecutor(outcome: outcome)
                let engine: any ZenMailEngine = isUpdate
                    ? RestoredDraftEngine()
                    : PreviewZenMailEngine()
                let store = MailStore(engine: engine, operations: executor)
                store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
                if isUpdate {
                    #expect(await store.restoreDraft(id: "draft-a") != .localFailure(.unexpectedOutput))
                }
                let result = await store.saveDraft(DraftSaveRequest(
                    draftID: "draft-a", mode: .compose, threadID: nil,
                    replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
                    subject: "", bodyHTML: ""
                )).value
                let (value, uiEnvelope) = try exactSuccess(result)
                let call = try #require(await executor.recordedCalls().first)
                let directEnvelope = await executor.execute(
                    id: call.id, input: call.input, context: call.context)
                #expect(call.id == (isUpdate ? "updateDraft" : "createDraft"))
                #expect(value == MailOperationDraftResult(
                    disposition: disposition,
                    syncState: syncState
                ))
                #expect(uiEnvelope == directEnvelope)
                #expect(uiEnvelope.outcome == outcome)
            }
        }
    }

    for disposition in [
        MailOperationDeleteDraftDisposition.localTombstoned,
        .remoteDeleted,
        .remoteAlreadyAbsent,
    ] {
        let outcome = MailOperationOutcome.success(
            outputSchema: MailOperationSchema(name: "deleteDraft.output", version: 7),
            output: .deleteDraft(disposition: disposition)
        )
        let executor = StaticOutcomeUIExecutor(outcome: outcome)
        let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
        store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
        let (value, uiEnvelope) = try exactSuccess(await store.deleteDraft(id: "draft-a").value)
        let call = try #require(await executor.recordedCalls().first)
        let directEnvelope = await executor.execute(
            id: call.id, input: call.input, context: call.context)
        #expect(value == disposition)
        #expect(uiEnvelope == directEnvelope)
        #expect(uiEnvelope.outcome == outcome)
    }

    let searchOutput = MailOperationOutput.searchMail(
        threads: [MailOperationThread(
            id: "result", sender: "Sender", senderEmail: "sender@example.com",
            subject: "Subject", snippet: "Snippet", timestamp: 123,
            isUnread: true, messageCount: 2, attachmentNames: ["file.pdf"]
        )],
        nextPageToken: "next"
    )
    let searchOutcome = MailOperationOutcome.success(
        outputSchema: MailOperationSchema(name: "searchMail.output", version: 7),
        output: searchOutput
    )
    let searchExecutor = StaticOutcomeUIExecutor(outcome: searchOutcome)
    let searchStore = MailStore(engine: PreviewZenMailEngine(), operations: searchExecutor)
    searchStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let (page, uiEnvelope) = try exactSuccess(await searchStore.runBackendSearch("needle"))
    let searchCall = try #require(await searchExecutor.recordedCalls().first)
    let directEnvelope = await searchExecutor.execute(
        id: searchCall.id, input: searchCall.input, context: searchCall.context)
    #expect(page.nextPageToken == "next")
    #expect(page.threads.map(\.id) == ["result"])
    #expect(uiEnvelope == directEnvelope)
    #expect(uiEnvelope.outcome == searchOutcome)
}

@MainActor
@Test func everyStableFailureHasExactParityAcrossAllEightAdapters() async throws {
    let codes: [MailOperationFailureCode] = [
        .unsupportedOperation, .invalidInput, .unauthorized, .approvalRequired,
        .approvalDenied, .idempotencyConflict, .operationInProgress,
        .resultNotReplayable, .accountNotFound, .resourceNotFound, .cancelled,
        .executionFailed,
    ]
    let draft = DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Body</p>"
    )

    for code in codes {
        for adapter in FailureAdapter.allCases {
            let failure = MailOperationFailure(code: code, reason: "reason", field: "field")
            let executor = StaticOutcomeUIExecutor(outcome: .failure(failure))
            let engine: any ZenMailEngine = adapter == .updateDraft
                ? RestoredDraftEngine()
                : PreviewZenMailEngine()
            let requestID = UUID()
            let store = MailStore(
                engine: engine,
                operations: executor,
                uuid: { requestID }
            )
            store.handleActiveAccountChange(id: "account-a", email: "a@example.com")

            let uiEnvelope: MailOperationEnvelope
            switch adapter {
            case .archive:
                await store.load(force: true)
                let before = store.threads.count
                uiEnvelope = try exactExecutorFailure(await store.archiveSelected().value)
                // Executor rejection must restore the optimistic row and clear
                // its session tombstone; parity here concerns the exact typed
                // envelope, not preserving a failed projection.
                #expect(store.threads.count == before)
            case .markRead:
                await store.load(force: true)
                let id = try #require(store.selectedThreadID)
                let beforeUnread = store.threads.first { $0.id == id }?.isUnread
                uiEnvelope = try exactExecutorFailure(await store.markThreadRead(id: id).value)
                #expect(store.threads.first { $0.id == id }?.isUnread == beforeUnread)
            case .markUnread:
                await store.load(force: true)
                let id = try #require(store.selectedThreadID)
                let beforeUnread = store.threads.first { $0.id == id }?.isUnread
                uiEnvelope = try exactExecutorFailure(await store.markThreadUnread(id: id).value)
                #expect(store.threads.first { $0.id == id }?.isUnread == beforeUnread)
            case .snooze:
                await store.load(force: true)
                let before = store.threads.count
                uiEnvelope = try exactExecutorFailure(
                    await store.snoozeSelected(until: 1_800_000_000).value)
                #expect(store.threads.count == before)
            case .createDraft:
                uiEnvelope = try exactExecutorFailure(await store.saveDraft(draft).value)
            case .updateDraft:
                #expect(await store.restoreDraft(id: draft.draftID) != .localFailure(.unexpectedOutput))
                uiEnvelope = try exactExecutorFailure(await store.saveDraft(draft).value)
            case .deleteDraft:
                uiEnvelope = try exactExecutorFailure(await store.deleteDraft(id: draft.draftID).value)
            case .search:
                uiEnvelope = try exactExecutorFailure(await store.runBackendSearch("needle"))
                #expect(store.searchResults(for: "needle") == nil)
            }

            let call = try #require(await executor.recordedCalls().first)
            let directEnvelope = await executor.execute(
                id: call.id,
                input: call.input,
                context: call.context
            )
            #expect(uiEnvelope == directEnvelope)
            #expect(uiEnvelope.outcome == .failure(failure))
        }
    }
}

@MainActor
@Test func restoredDraftUpdatesWhileFirstSaveCreatesAndFailurePreservesContent() async throws {
    let request = DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: ["to@example.com"], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Unsaved editor content</p>"
    )

    let createExecutor = UIRecordingExecutor()
    let createStore = MailStore(engine: PreviewZenMailEngine(), operations: createExecutor)
    createStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    _ = await createStore.saveDraft(request).value
    #expect(await createExecutor.recordedCalls().map(\.id) == ["createDraft"])

    let updateExecutor = UIRecordingExecutor()
    let updateStore = MailStore(engine: RestoredDraftEngine(), operations: updateExecutor)
    updateStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    #expect(await updateStore.restoreDraft(id: request.draftID) != .localFailure(.unexpectedOutput))
    _ = await updateStore.saveDraft(request).value
    #expect(await updateExecutor.recordedCalls().map(\.id) == ["updateDraft"])

    let failure = MailOperationFailure(code: .executionFailed, reason: "offline", field: nil)
    let failureExecutor = StaticOutcomeUIExecutor(outcome: .failure(failure))
    let failureStore = MailStore(engine: PreviewZenMailEngine(), operations: failureExecutor)
    failureStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    _ = await failureStore.saveDraft(request).value
    let captured = try #require(await failureExecutor.recordedCalls().first)
    #expect(try JSONDecoder().decode(DraftOperationInput.self, from: captured.input).bodyHTML
        == request.bodyHTML)
}

@MainActor
@Test func sameDraftMutationsExecuteInInvocationOrderAndAdvanceKnownState() async throws {
    func request(body: String) -> DraftSaveRequest {
        DraftSaveRequest(
            draftID: "draft-a", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["to@example.com"], cc: [], bcc: [],
            subject: "Subject", bodyHTML: body
        )
    }

    let consecutiveSaveExecutor = BlockingUIExecutor()
    let consecutiveSaveStore = MailStore(
        engine: PreviewZenMailEngine(), operations: consecutiveSaveExecutor)
    consecutiveSaveStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let firstSave = consecutiveSaveStore.saveDraft(request(body: "<p>First</p>"))
    let secondSave = consecutiveSaveStore.saveDraft(request(body: "<p>Second</p>"))

    await consecutiveSaveExecutor.waitForCalls(1)
    var calls = await consecutiveSaveExecutor.recordedCalls()
    #expect(calls.map(\.id) == ["createDraft"])
    #expect(try JSONDecoder().decode(DraftOperationInput.self, from: calls[0].input).bodyHTML
        == "<p>First</p>")
    await consecutiveSaveExecutor.release(at: 0)
    await consecutiveSaveExecutor.waitForCalls(2)
    calls = await consecutiveSaveExecutor.recordedCalls()
    #expect(calls.map(\.id) == ["createDraft", "updateDraft"])
    #expect(try JSONDecoder().decode(DraftOperationInput.self, from: calls[1].input).bodyHTML
        == "<p>Second</p>")
    await consecutiveSaveExecutor.release(at: 0)
    _ = try exactSuccess(await firstSave.value)
    _ = try exactSuccess(await secondSave.value)

    let saveDeleteExecutor = BlockingUIExecutor()
    let saveDeleteStore = MailStore(engine: PreviewZenMailEngine(), operations: saveDeleteExecutor)
    saveDeleteStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let save = saveDeleteStore.saveDraft(request(body: "<p>Save then delete</p>"))
    let delete = saveDeleteStore.deleteDraft(id: "draft-a")
    await saveDeleteExecutor.waitForCalls(1)
    #expect(await saveDeleteExecutor.recordedCalls().map(\.id) == ["createDraft"])
    await saveDeleteExecutor.release(at: 0)
    await saveDeleteExecutor.waitForCalls(2)
    #expect(await saveDeleteExecutor.recordedCalls().map(\.id)
        == ["createDraft", "deleteDraft"])
    await saveDeleteExecutor.release(at: 0)
    _ = try exactSuccess(await save.value)
    _ = try exactSuccess(await delete.value)

    let deleteSaveExecutor = BlockingUIExecutor()
    let deleteSaveStore = MailStore(engine: PreviewZenMailEngine(), operations: deleteSaveExecutor)
    deleteSaveStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let firstDelete = deleteSaveStore.deleteDraft(id: "draft-a")
    let followingSave = deleteSaveStore.saveDraft(request(body: "<p>Delete then save</p>"))
    await deleteSaveExecutor.waitForCalls(1)
    #expect(await deleteSaveExecutor.recordedCalls().map(\.id) == ["deleteDraft"])
    await deleteSaveExecutor.release(at: 0)
    await deleteSaveExecutor.waitForCalls(2)
    let deleteSaveCalls = await deleteSaveExecutor.recordedCalls()
    #expect(deleteSaveCalls.map(\.id) == ["deleteDraft", "createDraft"])
    #expect(try JSONDecoder().decode(
        DraftOperationInput.self, from: deleteSaveCalls[1].input
    ).bodyHTML == "<p>Delete then save</p>")
    await deleteSaveExecutor.release(at: 0)
    _ = try exactSuccess(await firstDelete.value)
    _ = try exactSuccess(await followingSave.value)
}

@MainActor
@Test func queuedDraftMutationsKeepTheirCapturedAccountAfterVisibleAccountSwitch() async throws {
    func request(body: String) -> DraftSaveRequest {
        DraftSaveRequest(
            draftID: "draft-a", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Subject", bodyHTML: body
        )
    }

    let saveExecutor = FirstCallBlockingUIExecutor()
    let saveStore = MailStore(engine: PreviewZenMailEngine(), operations: saveExecutor)
    saveStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let firstSave = saveStore.saveDraft(request(body: "<p>First</p>"))
    let secondSave = saveStore.saveDraft(request(body: "<p>Newest</p>"))
    await saveExecutor.waitForFirstCall()
    saveStore.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await saveExecutor.releaseFirstCall()
    _ = await firstSave.value
    _ = await secondSave.value

    let saveCalls = await saveExecutor.recordedCalls()
    #expect(saveCalls.map(\.id) == ["createDraft", "updateDraft"])
    #expect(saveCalls.allSatisfy { $0.context.accountID == "account-a" })
    #expect(try JSONDecoder().decode(
        DraftOperationInput.self,
        from: try #require(saveCalls.last).input
    ).bodyHTML == "<p>Newest</p>")

    let deleteExecutor = FirstCallBlockingUIExecutor()
    let deleteStore = MailStore(engine: PreviewZenMailEngine(), operations: deleteExecutor)
    deleteStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let save = deleteStore.saveDraft(request(body: "<p>Save then delete</p>"))
    let delete = deleteStore.deleteDraft(id: "draft-a")
    await deleteExecutor.waitForFirstCall()
    deleteStore.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await deleteExecutor.releaseFirstCall()
    _ = await save.value
    _ = await delete.value

    let deleteCalls = await deleteExecutor.recordedCalls()
    #expect(deleteCalls.map(\.id) == ["createDraft", "deleteDraft"])
    #expect(deleteCalls.allSatisfy { $0.context.accountID == "account-a" })
}

@MainActor
@Test func saveWaitsForAuthoritativeRestoreBeforeChoosingCreateOrUpdate() async throws {
    let engine = GatedDraftReadEngine()
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: engine, operations: executor)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")

    let restore = Task { @MainActor in await store.restoreDraft(id: "draft-a") }
    await engine.gate.waitUntilStarted()
    let save = store.saveDraft(DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Newest editor body</p>"
    ))
    await Task.yield()
    #expect(await executor.recordedCalls().isEmpty)

    await engine.gate.release(DraftRecord(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, gmailDraftID: "gmail-draft-a",
        to: [], cc: [], bcc: [], subject: "Old", bodyHTML: "<p>Old</p>",
        syncState: .synced, updatedAt: Date()
    ))
    _ = await restore.value
    _ = try exactSuccess(await save.value)

    let call = try #require(await executor.recordedCalls().first)
    #expect(call.id == "updateDraft")
    #expect(call.context.accountID == "account-a")
    #expect(try JSONDecoder().decode(DraftOperationInput.self, from: call.input).bodyHTML
        == "<p>Newest editor body</p>")
}

@MainActor
@Test func confirmedAccountRemovalInvalidatesKnownDraftExistenceBeforeReadd() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewZenMailEngine(), operations: executor)
    let draft = DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Body</p>"
    )
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    _ = await store.saveDraft(draft).value
    _ = await store.saveDraft(draft).value
    #expect(await executor.recordedCalls().map(\.id) == ["createDraft", "updateDraft"])

    store.reconcileKnownAccounts(["account-b"])
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    store.reconcileKnownAccounts(["account-a", "account-b"])
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    _ = await store.saveDraft(draft).value

    #expect(await executor.recordedCalls().map(\.id)
        == ["createDraft", "updateDraft", "createDraft"])
}

@MainActor
@Test func completedDraftTailsAreReleasedWithoutAnOlderCompletionRemovingANewerTail() async throws {
    let completedExecutor = UIRecordingExecutor()
    let completedStore = MailStore(engine: PreviewZenMailEngine(), operations: completedExecutor)
    completedStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    for index in 0..<3 {
        _ = await completedStore.saveDraft(DraftSaveRequest(
            draftID: "draft-\(index)", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Subject", bodyHTML: "<p>\(index)</p>"
        )).value
    }
    #expect(try #require(draftOperationTailCount(in: completedStore)) == 0)

    let blockedExecutor = BlockingUIExecutor()
    let blockedStore = MailStore(engine: PreviewZenMailEngine(), operations: blockedExecutor)
    blockedStore.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let request = DraftSaveRequest(
        draftID: "draft-a", mode: .compose, threadID: nil,
        replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
        subject: "Subject", bodyHTML: "<p>Body</p>"
    )
    let older = blockedStore.saveDraft(request)
    let newer = blockedStore.saveDraft(request)
    await blockedExecutor.waitForCalls(1)
    #expect(try #require(draftOperationTailCount(in: blockedStore)) == 1)

    await blockedExecutor.release(at: 0)
    await blockedExecutor.waitForCalls(2)
    #expect(try #require(draftOperationTailCount(in: blockedStore)) == 1)
    await blockedExecutor.release(at: 0)
    _ = await older.value
    _ = await newer.value
    #expect(try #require(draftOperationTailCount(in: blockedStore)) == 0)
}
