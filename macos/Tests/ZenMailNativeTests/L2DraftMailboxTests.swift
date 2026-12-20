// SPDX-License-Identifier: MIT
//
// This file contains executable tests for L2 Draft Mailbox Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct L2DraftMailboxTests {
    @Test func draftMailboxRowsWireOpenDeleteAndFullComposeSeeding() throws {
        let testURL = URL(fileURLWithPath: #filePath)
        let sourceRoot = testURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative")
        let list = try String(
            contentsOf: sourceRoot.appendingPathComponent("Views/ThreadListView.swift"),
            encoding: .utf8
        )
        let compose = try String(
            contentsOf: sourceRoot.appendingPathComponent("Views/Overlays.swift"),
            encoding: .utf8
        )
        let content = try String(
            contentsOf: sourceRoot.appendingPathComponent("Views/ContentView.swift"),
            encoding: .utf8
        )
        let models = try String(
            contentsOf: sourceRoot.appendingPathComponent("Models/MailModels.swift"),
            encoding: .utf8
        )
        let persistence = try String(
            contentsOf: sourceRoot.appendingPathComponent("Persistence/MailPersistenceController.swift"),
            encoding: .utf8
        )

        #expect(list.contains("store.beginDraft(threadID: thread.id)"))
        #expect(
            list.contains("if store.mailbox == .drafts"),
            "Only the Drafts mailbox should route a row directly into the draft editor"
        )
        #expect(
            !list.contains("if thread.isDraft || store.mailbox == .drafts"),
            "An autosaved reply must not replace the normal conversation-open behavior"
        )
        #expect(list.contains("store.deleteDraftThread(threadID: thread.id)"))
        #expect(content.contains("store.beginDraft(threadID:"))
        #expect(
            content.contains("if store.mailbox == .drafts"),
            "Keyboard open should route directly to compose only from Drafts"
        )
        #expect(models.contains("var isDraft: Bool = false"), "The lightweight thread projection must retain Gmail's draft state")
        #expect(persistence.contains("isDraft: thread.value(forKey: \"inDraft\") as? Bool ?? false"))
        for field in ["draft.to", "draft.cc", "draft.bcc", "draft.subject", "draft.bodyHTML", "draft.attachments"] {
            #expect(compose.contains(field))
        }
    }

    @Test func syncedDraftThreadIdentityIsAccountScopedAndQueryable() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "a", email: "a@example.test", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "b", email: "b@example.test", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        let request = DraftSaveRequest(
            draftID: "draft-a",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["recipient@example.test"],
            cc: [],
            bcc: [],
            subject: "Subject",
            bodyHTML: "<p>Body</p>"
        )
        _ = try persistence.upsertDraft(accountID: accountA.id, request: request, syncState: .dirty)

        _ = try persistence.markDraftSynced(
            accountID: accountA.id,
            draftID: request.draftID,
            gmailDraftID: "gmail-draft",
            threadID: "gmail-thread"
        )

        #expect(try persistence.draft(accountID: accountA.id, threadID: "gmail-thread")?.draftID == request.draftID)
        #expect(try persistence.draft(accountID: accountB.id, threadID: "gmail-thread") == nil)
    }

    @MainActor
    @Test func draftRowResolvesToAnEditableComposePrefill() async throws {
        let draft = l2DraftRecord()
        let engine = L2DraftMailboxEngine(draft: draft)
        let store = MailStore(engine: engine, operations: L2DraftMailboxOperations())
        store.handleActiveAccountChange(id: "account", email: "account@example.test")
        store.selectMailbox(.drafts)
        await store.load(force: true)
        let threadID = try #require(store.selectedThreadID)

        #expect(await store.beginDraft(threadID: threadID))

        #expect(store.composePrefill?.draft == draft)
        #expect(store.composePrefill?.accountID == "account")
        #expect(store.composePrefill?.draftID == draft.draftID)
    }

    @MainActor
    @Test func draftBearingConversationResolvesToAnEditableComposePrefillOutsideDrafts() async {
        let draft = l2DraftRecord()
        let store = MailStore(
            engine: L2DraftMailboxEngine(draft: draft),
            operations: L2DraftMailboxOperations()
        )
        store.handleActiveAccountChange(id: "account", email: "account@example.test")
        store.selectMailbox(.allMail)

        #expect(await store.beginDraft(threadID: draft.threadID ?? ""))
        #expect(store.composePrefill?.draft == draft)
    }

    @MainActor
    @Test func deletingDraftRowIsOptimisticAndUsesTheResolvedDraftID() async throws {
        let draft = l2DraftRecord()
        let operations = L2DraftMailboxOperations()
        let store = MailStore(engine: L2DraftMailboxEngine(draft: draft), operations: operations)
        store.handleActiveAccountChange(id: "account", email: "account@example.test")
        store.selectMailbox(.drafts)
        await store.load(force: true)
        let threadID = try #require(store.selectedThreadID)

        let task = store.deleteDraftThread(threadID: threadID)
        #expect(store.threads.isEmpty)
        _ = await task.value

        #expect(await operations.deletedDraftIDs == [draft.draftID])
    }

    @MainActor
    @Test func failedDraftDeletionRestoresTheExactMailboxRow() async throws {
        let draft = l2DraftRecord()
        let operations = L2DraftMailboxOperations(deleteFails: true)
        let store = MailStore(engine: L2DraftMailboxEngine(draft: draft), operations: operations)
        store.handleActiveAccountChange(id: "account", email: "account@example.test")
        store.selectMailbox(.drafts)
        await store.load(force: true)
        let original = store.threads
        let threadID = try #require(store.selectedThreadID)

        let result = await store.deleteDraftThread(threadID: threadID).value

        #expect(store.threads == original)
        #expect(store.selectedThreadID == threadID)
        guard case .executorFailure = result else {
            Issue.record("failed draft deletion must preserve the executor failure")
            return
        }
    }

    @MainActor
    @Test func olderDraftOpenCannotOverwriteANewerComposePrefill() async throws {
        let engine = OutOfOrderDraftOpenEngine()
        let store = makeTestMailStore(engine: engine)
        store.selectMailbox(.drafts)
        await store.load(force: true)
        let threadIDs = store.threads.map(\.id)
        #expect(threadIDs == ["draft-thread-a", "draft-thread-b"])

        let older = Task { await store.beginDraft(threadID: threadIDs[0]) }
        try await engine.waitUntilRequested(threadIDs[0])
        let newer = Task { await store.beginDraft(threadID: threadIDs[1]) }
        try await engine.waitUntilRequested(threadIDs[1])

        await engine.resolve(threadID: threadIDs[1])
        #expect(await newer.value)
        #expect(store.composePrefill?.draftID == "draft-b")

        await engine.resolve(threadID: threadIDs[0])
        #expect(await older.value == false)
        #expect(store.composePrefill?.draftID == "draft-b")
    }

    @MainActor
    @Test func draftOpenIsInvalidatedByMailboxAccountAndLabelRoundTrips() async throws {
        do {
            let engine = OutOfOrderDraftOpenEngine()
            let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
            store.selectMailbox(.drafts)
            await store.load(force: true)
            let threadID = try #require(store.selectedThreadID)
            let pending = Task { await store.beginDraft(threadID: threadID) }
            try await engine.waitUntilRequested(threadID)

            store.selectMailbox(.inbox)
            store.selectMailbox(.drafts)
            await engine.resolve(threadID: threadID)

            #expect(await pending.value == false)
            #expect(store.composePrefill == nil)
        }

        do {
            let engine = OutOfOrderDraftOpenEngine()
            let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
            store.selectMailbox(.drafts)
            await store.load(force: true)
            let threadID = try #require(store.selectedThreadID)
            let pending = Task { await store.beginDraft(threadID: threadID) }
            try await engine.waitUntilRequested(threadID)

            store.handleActiveAccountChange(id: "other-account", email: "other@example.test")
            store.handleActiveAccountChange(id: "test-account", email: "test@example.test")
            await engine.resolve(threadID: threadID)

            #expect(await pending.value == false)
            #expect(store.composePrefill == nil)
        }

        do {
            let engine = OutOfOrderDraftOpenEngine()
            let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
            store.selectMailbox(.drafts)
            await store.load(force: true)
            await store.loadLabels(force: true)
            let label = try #require(store.userLabels.first)
            let threadID = try #require(store.selectedThreadID)
            let pending = Task { await store.beginDraft(threadID: threadID) }
            try await engine.waitUntilRequested(threadID)

            await store.selectUserLabel(label)
            store.selectMailbox(.drafts)
            await engine.resolve(threadID: threadID)

            #expect(await pending.value == false)
            #expect(store.composePrefill == nil)
        }
    }

    @MainActor
    @Test func sendingAnOpenedDraftRemovesItsMailboxRowImmediately() async throws {
        let draft = l2DraftRecord()
        let engine = L2DraftMailboxEngine(draft: draft)
        let store = MailStore(engine: engine, operations: L2DraftMailboxOperations())
        store.handleActiveAccountChange(id: "account", email: "account@example.test")
        store.selectMailbox(.drafts)
        await store.load(force: true)
        let threadID = try #require(store.selectedThreadID)
        let email = OutgoingEmail(
            to: draft.to,
            subject: draft.subject,
            bodyHTML: draft.bodyHTML,
            threadID: threadID,
            draftID: draft.draftID
        )

        _ = try await store.send(email)

        #expect(store.threads.isEmpty)
    }
}

private actor OutOfOrderDraftOpenEngine: ZenMailEngine {
    private var continuations: [String: CheckedContinuation<DraftRecord?, Never>] = [:]
    private var requested: Set<String> = []

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        guard mailbox == .drafts else { return [] }
        return [Self.thread(id: "draft-thread-a"), Self.thread(id: "draft-thread-b")]
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    func labels(accountID: String) async throws -> [GmailLabel] {
        [GmailLabel(id: "Label_Test", name: "Test")]
    }

    func draft(threadID: String, accountID: String) async throws -> DraftRecord? {
        requested.insert(threadID)
        return await withCheckedContinuation { continuations[threadID] = $0 }
    }

    func waitUntilRequested(_ threadID: String) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !requested.contains(threadID), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard requested.contains(threadID) else { throw DraftOpenWaitError.timedOut(threadID) }
    }

    func resolve(threadID: String) {
        let suffix = threadID == "draft-thread-a" ? "a" : "b"
        continuations.removeValue(forKey: threadID)?.resume(returning: DraftRecord(
            draftID: "draft-\(suffix)",
            mode: .compose,
            threadID: threadID,
            replyToRFCMessageID: nil,
            gmailDraftID: "gmail-\(suffix)",
            to: ["recipient@example.test"],
            cc: [],
            bcc: [],
            subject: "Draft \(suffix.uppercased())",
            bodyHTML: "<p>\(suffix)</p>",
            syncState: .synced,
            updatedAt: Date(timeIntervalSince1970: 100)
        ))
    }

    private static func thread(id: String) -> MailThread {
        MailThread(
            id: id,
            sender: "Draft",
            senderEmail: "account@example.test",
            subject: id,
            snippet: "Draft body",
            dateLabel: "",
            categories: [],
            avatarText: "D",
            isUnread: false,
            bodyPreview: "Draft body",
            bodyHTML: "<p>Draft body</p>"
        )
    }
}

private enum DraftOpenWaitError: Error {
    case timedOut(String)
}

private func l2DraftRecord() -> DraftRecord {
    DraftRecord(
        draftID: "local-draft",
        mode: .compose,
        threadID: "gmail-thread",
        replyToRFCMessageID: nil,
        gmailDraftID: "gmail-draft",
        to: ["recipient@example.test"],
        cc: ["copy@example.test"],
        bcc: [],
        subject: "Draft subject",
        bodyHTML: "<p>Draft body</p>",
        syncState: .synced,
        updatedAt: Date(timeIntervalSince1970: 100)
    )
}

private final class L2DraftMailboxEngine: ZenMailEngine, @unchecked Sendable {
    let draftRecord: DraftRecord

    init(draft: DraftRecord) {
        draftRecord = draft
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        guard mailbox == .drafts else { return [] }
        return [MailThread(
            id: draftRecord.threadID ?? "",
            sender: "Draft",
            senderEmail: "account@example.test",
            subject: draftRecord.subject,
            snippet: "Draft body",
            dateLabel: "",
            categories: [],
            avatarText: "D",
            isUnread: false,
            bodyPreview: "Draft body",
            bodyHTML: draftRecord.bodyHTML,
            date: draftRecord.updatedAt
        )]
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    func draft(threadID: String, accountID: String) async throws -> DraftRecord? {
        draftRecord.threadID == threadID ? draftRecord : nil
    }
    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        SentMessageResult(
            gmailMessageID: "sent-message",
            threadID: email.threadID ?? "",
            date: Date(),
            senderEmail: accountID,
            bodyHTML: email.bodyHTML,
            subject: email.subject,
            rfcMessageID: "sent-rfc"
        )
    }
}

private actor L2DraftMailboxOperations: MailOperationUIOperating {
    private(set) var deletedDraftIDs: [String] = []
    let deleteFails: Bool

    init(deleteFails: Bool = false) {
        self.deleteFails = deleteFails
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .failure(.init(code: .unsupportedOperation, reason: nil, field: nil))
        )
    }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        deletedDraftIDs.append(draftID)
        if deleteFails {
            return MailOperationEnvelope(
                operationID: "deleteDraft",
                requestID: requestID,
                outcome: .failure(.init(code: .executionFailed, reason: "offline", field: nil))
            )
        }
        return MailOperationEnvelope(
            operationID: "deleteDraft",
            requestID: requestID,
            outcome: .success(
                outputSchema: .init(name: "deleteDraft.output", version: 1),
                output: .deleteDraft(disposition: .remoteDeleted)
            )
        )
    }
}
