// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Send Email Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

// MARK: - Recipient parsing

@Test func parseRecipientsSplitsOnCommasSemicolonsAndWhitespace() {
    let parsed = RecipientParsing.parse("a@b.com, c@d.com; e@f.co g@h.io")
    #expect(parsed == ["a@b.com", "c@d.com", "e@f.co", "g@h.io"])
}

@Test func parseRecipientsDropsEmptyEntriesAndTrims() {
    #expect(RecipientParsing.parse("  a@b.com ,, ,") == ["a@b.com"])
    #expect(RecipientParsing.parse("") == [])
}

@Test func validEmailRequiresUserAtDomainWithTLD() {
    #expect(RecipientParsing.isValidEmail("jordan@example.com"))
    #expect(RecipientParsing.isValidEmail("a.b+tag@sub.domain.co"))
    #expect(!RecipientParsing.isValidEmail("nope"))
    #expect(!RecipientParsing.isValidEmail("nope@"))
    #expect(!RecipientParsing.isValidEmail("@example.com"))
    #expect(!RecipientParsing.isValidEmail("a@b"))
}

@Test func invalidRecipientsAreReportedNotSilentlyDropped() {
    // A typo'd address must fail validation loudly — silently dropping it
    // would send the email to fewer people than the user wrote.
    let invalid = RecipientParsing.firstInvalid(in: "a@b.com, oops, c@d.com")
    #expect(invalid == "oops")
    #expect(RecipientParsing.firstInvalid(in: "a@b.com, c@d.com") == nil)
}

// MARK: - Store send behavior

private final class SendSpyEngine: ZenMailEngine, @unchecked Sendable {
    var sent: [OutgoingEmail] = []
    var sentAccountIDs: [String] = []
    var sendDelayNanos: UInt64 = 0
    var failWith: String?
    var scheduled: [String: OutgoingEmail] = [:]
    var scheduledAccountIDs: [String] = []
    var scheduleGate: SendCancellationGate?
    var cancelGate: SendCancellationGate?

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

    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        if let failWith { throw SendFailure(message: failWith) }
        if sendDelayNanos > 0 { try? await Task.sleep(nanoseconds: sendDelayNanos) }
        sent.append(email)
        return SentMessageResult(
            gmailMessageID: "sent-\(sent.count)",
            threadID: email.threadID ?? "",
            date: Date(timeIntervalSince1970: 0),
            senderEmail: "",
            bodyHTML: email.bodyHTML,
            subject: email.subject,
            rfcMessageID: ""
        )
    }

    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        sentAccountIDs.append(accountID)
        return try await send(email)
    }

    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt {
        if let scheduleGate { await scheduleGate.enterAndWait() }
        let actionID = "send-\(requestID.uuidString.lowercased())"
        let pending = executeAfter.timeIntervalSinceNow > 0.1
        scheduledAccountIDs.append(accountID)
        if pending { scheduled[actionID] = email }
        return PendingSendReceipt(actionID: actionID, executeAfter: executeAfter, pending: pending)
    }

    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail? {
        if let cancelGate { await cancelGate.enterAndWait() }
        return scheduled.removeValue(forKey: actionID)
    }
}

private actor SendCancellationGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private struct SendFailure: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@Test func sendForwardsTheFullRequestToTheEngine() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)

    let email = OutgoingEmail(
        to: ["a@b.com"], cc: ["c@d.com"], bcc: ["e@f.co"],
        subject: "Hi", bodyHTML: "<p>Hello</p>",
        replyToRFCMessageID: "msg-1", threadID: "thread-1"
    )
    try await store.send(email)

    #expect(engine.sent.count == 1)
    #expect(engine.sent.first == email)
    #expect(engine.sentAccountIDs == ["test-account"])
}

@Test func sendFailureSurfacesTheError() async {
    let engine = SendSpyEngine()
    engine.failWith = "SMTP exploded"
    let store = makeTestMailStore(engine: engine)

    var thrown: Error?
    do {
        try await store.send(OutgoingEmail(to: ["a@b.com"], subject: "x", bodyHTML: ""))
    } catch {
        thrown = error
    }

    #expect(thrown != nil)
    #expect(store.isSending == false)
}

@Test func concurrentSecondSendIsIgnoredWhileFirstIsInFlight() async throws {
    // The sync loop or a double ⌘↩ must not dispatch the same email twice.
    let engine = SendSpyEngine()
    engine.sendDelayNanos = 50_000_000
    let store = makeTestMailStore(engine: engine)
    let email = OutgoingEmail(to: ["a@b.com"], subject: "once", bodyHTML: "")

    async let first = store.send(email)
    async let second = store.send(email)
    _ = try? await (first, second)

    #expect(engine.sent.count == 1)
}

@Test func delayedSendPublishesOnePendingPayloadAndUndoRestoresItExactly() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    let email = OutgoingEmail(
        to: ["a@b.com"],
        cc: ["c@d.com"],
        subject: "Undo me",
        bodyHTML: "<p>Exact</p>",
        draftID: "draft-undo"
    )

    let pending = try #require(try await store.sendWithUndo(
        email,
        accountID: "test-account",
        delaySeconds: 10
    ))

    #expect(pending.email == email)
    #expect(store.pendingSends == [pending])
    #expect(engine.scheduledAccountIDs == ["test-account"])

    let undo = await store.undoPendingSend(presentationID: pending.id)
    guard case .cancelled(let prefill) = undo else {
        Issue.record("Expected the still-pending send to be cancelled")
        return
    }
    #expect(prefill.accountID == "test-account")
    #expect(prefill.draft?.to == email.to)
    #expect(prefill.draft?.cc == email.cc)
    #expect(prefill.draft?.subject == email.subject)
    #expect(prefill.draft?.bodyHTML == email.bodyHTML)
    #expect(store.composePrefill == prefill)
    #expect(store.pendingSends.isEmpty)
}

@Test func inlineReplyAppearsBeforeTheDurableQueueAcknowledgesIt() async throws {
    let engine = SendSpyEngine()
    let gate = SendCancellationGate()
    engine.scheduleGate = gate
    let store = makeTestMailStore(engine: engine)
    store.openedThreadID = "thread-inline"
    let email = OutgoingEmail(
        to: ["friend@example.com"],
        subject: "Re: Instant",
        bodyHTML: "<p>Visible immediately</p><script>window.bad = true</script>",
        fromIdentity: SendAsIdentity(
            email: "me@example.com",
            displayName: "Me",
            signatureHTML: "",
            isPrimary: true
        ),
        replyToRFCMessageID: "<original@example.com>",
        threadID: "thread-inline",
        draftID: "reply:thread-inline"
    )

    let send = Task {
        try await store.sendWithUndo(
            email,
            accountID: "test-account",
            delaySeconds: 10
        )
    }
    await gate.waitUntilEntered()

    let beforeAcknowledgement = store.pendingSendsForOpenedThread.last
    #expect(beforeAcknowledgement?.phase == .scheduling)
    #expect(beforeAcknowledgement?.actionID == nil)
    let projected = beforeAcknowledgement.flatMap(PendingSendMessageProjection.make)
    #expect(projected?.threadID == "thread-inline")
    #expect(projected?.bodyHTML.contains("Visible immediately") == true)
    #expect(projected?.bodyHTML.contains("<script") == false)
    #expect(store.openedMessages.isEmpty)

    await gate.release()
    let acknowledged = try await send.value
    #expect(acknowledged?.phase == .undoable)
    #expect(store.pendingSendsForOpenedThread.last?.actionID == acknowledged?.actionID)
}

@Test func inlineReplyExpiryKeepsTheOutgoingMessageUntilAuthoritativeMailArrives() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    store.openedThreadID = "thread-inline"
    let pending = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Stay visible",
            bodyHTML: "<p>Do not disappear</p>",
            threadID: "thread-inline",
            draftID: "reply:thread-inline"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))

    store.dismissPendingSend(presentationID: pending.id)

    #expect(store.pendingSendsForOpenedThread.last?.phase == .dispatching)
    #expect(
        store.pendingSendsForOpenedThread.last.flatMap(PendingSendMessageProjection.make)?
            .bodyText?.contains("Do not disappear") == true
    )
}

@Test func rapidFollowUpsKeepBothMessagesAndTargetUndoAndExpiryExactly() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    store.openedThreadID = "thread-inline"
    let first = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Rapid",
            bodyHTML: "<p>First follow-up</p>",
            threadID: "thread-inline",
            draftID: "reply:first"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))
    let second = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Rapid",
            bodyHTML: "<p>Second follow-up</p>",
            threadID: "thread-inline",
            draftID: "reply:second"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))

    #expect(store.pendingSendsForOpenedThread.map(\.id) == [first.id, second.id])
    #expect(
        store.pendingSendsForOpenedThread.compactMap(PendingSendMessageProjection.make)
            .compactMap(\.bodyText)
            == ["First follow-up", "Second follow-up"]
    )

    store.dismissPendingSend(presentationID: first.id)
    #expect(store.pendingSendsForOpenedThread.map(\.phase) == [.dispatching, .undoable])

    guard case .cancelled(let prefill) = await store.undoPendingSend(
        presentationID: second.id
    ) else {
        Issue.record("Expected Undo to cancel only the selected second follow-up")
        return
    }
    #expect(prefill.draft?.bodyHTML.contains("Second follow-up") == true)
    #expect(store.pendingSendsForOpenedThread.map(\.id) == [first.id])
    #expect(store.pendingSendsForOpenedThread.first?.phase == .dispatching)
}

@MainActor
@Test func pendingReplyDoesNotBlockOpeningTheNextInlineComposer() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load()
    store.openSelectedThread()
    let threadID = try #require(store.openedThreadID)
    _ = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Continue",
            bodyHTML: "<p>Already queued</p>",
            threadID: threadID,
            draftID: "reply:queued"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))

    store.hideReplyCard()
    store.showReplyCard(mode: .reply)

    #expect(store.isReplyCardVisible)
    #expect(store.pendingSendsForOpenedThread.count == 1)
}

@MainActor
@Test func onlyTheMatchingSendEventReconcilesAnInlineProjection() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    store.openedThreadID = "thread-inline"
    let pending = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Correlate",
            bodyHTML: "<p>One exact pending reply</p>",
            threadID: "thread-inline",
            draftID: "reply:thread-inline"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))
    let actionID = try #require(pending.actionID)

    store.handleEngineEvent(EngineEvent(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: "thread-inline",
        newCount: nil,
        sourceActionID: "some-other-send"
    ))
    #expect(store.pendingSendsForOpenedThread.last?.phase == .undoable)

    store.handleEngineEvent(EngineEvent(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: "thread-inline",
        newCount: nil,
        sourceActionID: actionID
    ))
    #expect(store.pendingSendsForOpenedThread.last?.phase == .awaitingConfirmation)

    for _ in 0..<20 where !store.pendingSends.isEmpty {
        await Task.yield()
    }
    #expect(store.pendingSends.isEmpty)
}

@MainActor
@Test func matchingEventAndLateExpiryOnlyMutateTheirExactPendingMessage() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    store.openedThreadID = "thread-inline"
    let first = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Correlate two",
            bodyHTML: "<p>First</p>",
            threadID: "thread-inline",
            draftID: "reply:event-first"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))
    let second = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Correlate two",
            bodyHTML: "<p>Second</p>",
            threadID: "thread-inline",
            draftID: "reply:event-second"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))
    let firstActionID = try #require(first.actionID)

    store.handleEngineEvent(EngineEvent(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: "thread-inline",
        newCount: nil,
        sourceActionID: firstActionID
    ))
    #expect(store.pendingSendsForOpenedThread.first?.phase == .awaitingConfirmation)
    #expect(store.pendingSendsForOpenedThread.last?.id == second.id)
    #expect(store.pendingSendsForOpenedThread.last?.phase == .undoable)

    store.dismissPendingSend(presentationID: first.id)
    #expect(
        store.pendingSends.first(where: { $0.id == first.id })?.phase
            == .awaitingConfirmation
    )
}

@Test func pendingSendCountdownUsesAbsoluteDatesAndClampsAtBothEnds() {
    let start = Date(timeIntervalSince1970: 1_000)
    let deadline = start.addingTimeInterval(10)

    #expect(PendingSendCountdown.secondsRemaining(until: deadline, now: start) == 10)
    #expect(PendingSendCountdown.secondsRemaining(
        until: deadline,
        now: start.addingTimeInterval(3.2)
    ) == 7)
    #expect(PendingSendCountdown.secondsRemaining(
        until: deadline,
        now: deadline.addingTimeInterval(1)
    ) == 0)
    #expect(PendingSendCountdown.fractionRemaining(
        from: start,
        until: deadline,
        now: start.addingTimeInterval(-1)
    ) == 1)
    #expect(PendingSendCountdown.fractionRemaining(
        from: start,
        until: deadline,
        now: deadline.addingTimeInterval(1)
    ) == 0)
}

@Test func zeroUndoWindowDispatchesWithoutPublishingPendingState() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)

    let pending = try await store.sendWithUndo(
        OutgoingEmail(
            to: ["a@b.com"],
            subject: "Immediate",
            bodyHTML: "<p>Now</p>",
            draftID: "draft-immediate"
        ),
        accountID: "test-account",
        delaySeconds: 0
    )

    #expect(pending == nil)
    #expect(store.pendingSends.isEmpty)
}

@Test func immediateSecondSendCannotRemoveAnEarlierUndoableMessage() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    let first = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["a@b.com"],
            subject: "First",
            bodyHTML: "<p>Keep me</p>",
            draftID: "draft-first"
        ),
        accountID: "test-account",
        delaySeconds: 10
    ))

    let immediate = try await store.sendWithUndo(
        OutgoingEmail(
            to: ["a@b.com"],
            subject: "Second",
            bodyHTML: "<p>Immediate</p>",
            draftID: "draft-second"
        ),
        accountID: "test-account",
        delaySeconds: 0
    )

    #expect(immediate == nil)
    #expect(store.pendingSends.map(\.id) == [first.id])
}

@Test func undoClaimRaceReportsAlreadySentAndDoesNotReopenCompose() async throws {
    let engine = SendSpyEngine()
    let store = makeTestMailStore(engine: engine)
    let pending = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["a@b.com"],
            subject: "Racing",
            bodyHTML: "<p>Claimed</p>",
            draftID: "draft-race"
        ),
        accountID: "test-account",
        delaySeconds: 5
    ))
    let actionID = try #require(pending.actionID)
    engine.scheduled.removeValue(forKey: actionID) // Simulate the queue claiming it first.

    #expect(
        await store.undoPendingSend(presentationID: pending.id) == .alreadySent
    )
    #expect(store.pendingSends.isEmpty)
    #expect(store.composePrefill == nil)
}

@Test func capsuleExpiryCannotHideAConcurrentSuccessfulUndo() async throws {
    let engine = SendSpyEngine()
    let gate = SendCancellationGate()
    engine.cancelGate = gate
    let store = makeTestMailStore(engine: engine)
    let pending = try #require(try await store.sendWithUndo(
        OutgoingEmail(
            to: ["a@b.com"],
            subject: "Boundary",
            bodyHTML: "<p>Keep undo</p>",
            draftID: "draft-boundary"
        ),
        accountID: "test-account",
        delaySeconds: 5
    ))

    let undo = Task {
        await store.undoPendingSend(presentationID: pending.id)
    }
    await gate.waitUntilEntered()
    store.dismissPendingSend(presentationID: pending.id)
    await gate.release()

    guard case .cancelled = await undo.value else {
        Issue.record("A won cancellation must still reopen compose at the expiry boundary")
        return
    }
    #expect(store.composePrefill?.draftID == "draft-boundary")
}
