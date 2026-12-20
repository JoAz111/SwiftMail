// SPDX-License-Identifier: MIT
//
// This file contains executable tests for sync reconciliation. Each test drives the production
// action path (the visible change and its intent staged in one transaction, then the durable
// action queue) against scripted Gmail outcomes and interleaved sync reads, and asserts what the
// user would see: a thread the user moved must never visibly move back unless Gmail itself says so
// after confirming, and a change Gmail refuses must come back with a reason.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct SyncReconciliationTests {
    @Test func archivePendingThenStaleSyncThenRestartStaysArchived() async throws {
        let directory = try reconciliationDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("ZenMail.sqlite")
        let persistence = try MailPersistenceController(storeURL: storeURL)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .transportFailure))

        try await perform(.archive, persistence: persistence, queue: queue)
        // Gmail has not applied the archive yet, so an ordinary sync still reports INBOX.
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])])])

        #expect(try inboxThreadIDs(persistence).contains("thread") == false)
        let reopened = try MailPersistenceController(storeURL: storeURL)
        #expect(try inboxThreadIDs(reopened).contains("thread") == false)
    }

    /// The visible change and its intent commit together, so a sync write that lands before the
    /// queue even runs cannot undo the press.
    @Test func syncLandingBetweenStagingAndQueueDoesNotUndoThePress() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))

        _ = try stage(.archive, persistence: persistence)
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])])])

        #expect(try inboxThreadIDs(persistence).contains("thread") == false)
    }

    @Test func staleSnapshotCommittedAfterAckDoesNotResurrect() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .succeed))

        // A read happens before the archive reaches Gmail and commits after Gmail accepts it.
        let staleRead = try read(persistence, [("m1", ["INBOX"])])
        try await perform(.archive, persistence: persistence, queue: queue)
        try persistence.upsertSyncedThreads([staleRead])
        #expect(try inboxThreadIDs(persistence).contains("thread") == false)

        // A read after acceptance reflects the archive and retires the intent.
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", [])])])
        #expect(try inboxThreadIDs(persistence).contains("thread") == false)

        // Once retired, Gmail is authoritative again: moving it back on another device wins.
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])])])
        #expect(try inboxThreadIDs(persistence).contains("thread"))
    }

    @Test func permanentFailureOfMarkReadRestoresUnreadAndExplainsWhy() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX", "UNREAD"])]))
        let events = ReconciliationEventRecorder()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in ScriptedGmailActionService(outcome: .rejected) },
            onEvent: { events.record($0) }
        )

        try await perform(.markRead, persistence: persistence, queue: queue)

        // Gmail refused, so the unread state the user still has in Gmail returns, with a reason.
        #expect(try thread(persistence)?.isUnread == true)
        #expect(events.events.filter { $0.kind == .actionRejected }.map(\.rejectedActionKind) == [.markRead])
    }

    @Test func rejectedSnoozeReturnsTheThreadToTheInbox() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .rejected))

        try await perform(.snooze, until: 2_000_000_000, persistence: persistence, queue: queue)

        // The snooze never reached Gmail: the thread must not sit hidden in Snoozed.
        #expect(try inboxThreadIDs(persistence).contains("thread"))
        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .snoozed).isEmpty)
    }

    @Test func replyAfterArchiveReturnsThreadToInbox() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .transportFailure))
        try await perform(.archive, persistence: persistence, queue: queue)

        try persistence.upsertSyncedThreads([
            try read(persistence, [("m1", ["INBOX"]), ("m2", ["INBOX", "UNREAD"])]),
        ])

        // The archive covered m1 only. Gmail puts a thread with a new reply back in the Inbox.
        #expect(try inboxThreadIDs(persistence).contains("thread"))
    }

    @Test func retryCapRollsBackOnlineFailuresButNotOfflineOnes() async throws {
        for online in [true, false] {
            let persistence = try MailPersistenceController(inMemory: true)
            try persistence.upsertAccount(testAccount, makeActive: true)
            try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
            let clock = ReconciliationClock()
            let queue = NativeActionQueue(
                persistence: persistence,
                serviceFactory: { _ in ScriptedGmailActionService(outcome: .transportFailure) },
                now: { clock.now },
                isNetworkOnline: { online }
            )
            try await perform(.archive, persistence: persistence, queue: queue)
            for _ in 1..<NativeActionQueue.maxTransportAttempts - 1 {
                clock.advance(hours: 1)
                await queue.drainReadyActions(account: testAccount)
            }
            // One attempt left: still the user's archive.
            #expect(try inboxThreadIDs(persistence).contains("thread") == false)

            clock.advance(hours: 1)
            await queue.drainReadyActions(account: testAccount)
            // Online, Gmail really is failing: roll back visibly. Offline (a flight), keep waiting.
            #expect(try inboxThreadIDs(persistence).contains("thread") == online)
        }
    }

    /// Only online transport failures spend attempts. Gmail rate limiting and app cancellation
    /// are waiting, not failing, so they must not bring the rollback closer.
    @Test func rateLimitAndCancellationDoNotSpendTransportAttempts() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let clock = ReconciliationClock()
        let gmail = ScriptedGmailActionService(outcome: .rateLimited)
        let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in gmail }, now: { clock.now })
        try await perform(.archive, persistence: persistence, queue: queue)
        for outcome in [ScriptedGmailActionService.Outcome.rateLimited, .cancelled] {
            await gmail.setOutcome(outcome)
            for _ in 0..<NativeActionQueue.maxTransportAttempts {
                clock.advance(hours: 1)
                await queue.drainReadyActions(account: testAccount)
            }
        }
        await gmail.setOutcome(.transportFailure)
        clock.advance(hours: 1)
        await queue.drainReadyActions(account: testAccount)

        #expect(try inboxThreadIDs(persistence).contains("thread") == false)
    }

    @Test func rejectedActionPublishesEventForItsThread() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let events = ReconciliationEventRecorder()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in ScriptedGmailActionService(outcome: .rejected) },
            onEvent: { events.record($0) }
        )

        try await perform(.archive, persistence: persistence, queue: queue)

        // The UI needs to know which change came back; a silent rollback reads as a glitch.
        let rejected = events.events.filter { $0.kind == .actionRejected }
        #expect(rejected.count == 1)
        #expect(rejected.first?.threadID == "thread")
        #expect(rejected.first?.accountID == testAccount.id)
        #expect(rejected.first?.rejectedActionKind == .archive)
    }

    /// Upgrade path: a store written before these attributes existed must migrate in place
    /// (unsynced actions are not rebuildable from Gmail) and its pending archive must survive a
    /// stale sync exactly like a new one.
    @Test func preFoldStoreMigratesInPlaceAndKeepsPendingArchive() throws {
        let directory = try reconciliationDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ZenMail.sqlite")
        let legacy = try makePreFoldStore(at: url) { context in
            try insertLegacyThread(in: context, messageLabels: ["INBOX"])
            try insertLegacyAction(.archive, status: .retrying, in: context)
        }
        try legacy.persistentStoreCoordinator.remove(#require(legacy.persistentStoreCoordinator.persistentStores.first))

        let persistence = try MailPersistenceController(storeURL: url)
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])])])

        #expect(try inboxThreadIDs(persistence).contains("thread") == false)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".recovery"))
    }

    /// A thread cached before confirmed labels were tracked, with no per-message labels, must
    /// still roll back when Gmail refuses: its visible labels are adopted as confirmed first.
    @Test func legacyThreadWithoutConfirmedLabelsStillRollsBack() async throws {
        let directory = try reconciliationDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ZenMail.sqlite")
        let legacy = try makePreFoldStore(at: url) { context in
            try insertLegacyThread(in: context, messageLabels: nil)
        }
        try legacy.persistentStoreCoordinator.remove(#require(legacy.persistentStoreCoordinator.persistentStores.first))
        let persistence = try MailPersistenceController(storeURL: url)

        let staged = try #require(try stage(.archive, persistence: persistence)?.action)
        #expect(try inboxThreadIDs(persistence).contains("thread") == false)

        // What the queue does when Gmail refuses the archive.
        try persistence.failAction(staged, error: "rejected")
        #expect(try inboxThreadIDs(persistence).contains("thread"))
    }

    /// Found by `SyncSimulationTests` (seed 5): star → unstar → star while the first star is still
    /// retrying. Treating the third press as a duplicate of the first dropped it, so Gmail ended
    /// unstarred while the row showed a star, and the next sync took the star away.
    @Test func repeatedToggleAfterAnInverseIsNotDedupedAway() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let gmail = ScriptedGmailActionService(outcome: .transportFailure)
        let clock = ReconciliationClock()
        let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in gmail }, now: { clock.now })

        for kind in [NativeActionKind.star, .unstar, .star] {
            try await perform(kind, persistence: persistence, queue: queue)
        }
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])])])
        #expect(try thread(persistence)?.isStarred == true)

        // Once Gmail is reachable the three presses replay in order and Gmail ends starred.
        await gmail.setOutcome(.succeed)
        for _ in 0..<3 {
            clock.advance(hours: 1)
            await queue.drainReadyActions(account: testAccount)
        }
        #expect(try persistence.claimReadyActions(now: .distantFuture, limit: 10, accountID: testAccount.id).isEmpty)
        #expect(try thread(persistence)?.isStarred == true)
    }

    /// Found by `SyncSimulationTests` (seed 1): a read that began before an unstar reached Gmail
    /// committed after a newer read had already confirmed the unstar, and put the star back.
    @Test func olderReadCommittedAfterNewerReadIsIgnored() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX", "STARRED"])], historyID: "100"))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .succeed))

        let oldRead = try read(persistence, [("m1", ["INBOX", "STARRED"])], historyID: "100")
        try await perform(.unstar, persistence: persistence, queue: queue)
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])], historyID: "105")])
        try persistence.upsertSyncedThreads([oldRead])

        #expect(try thread(persistence)?.isStarred == false)
    }

    /// A pass that started earlier can read a thread later than a hydrate that started after it.
    /// Freshness is Gmail's history order, not when the pass began: the fresher read must stick.
    @Test func fresherReadFromAnEarlierStartedPassIsNotDiscarded() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])], historyID: "100"))

        var fresher = reconciliationSnapshot(messages: [("m1", ["INBOX"]), ("m2", ["INBOX"])], historyID: "110")
        fresher.fetchEpoch = try persistence.beginSyncRead()
        var staler = reconciliationSnapshot(messages: [("m1", ["INBOX"])], historyID: "105")
        staler.fetchEpoch = try persistence.beginSyncRead()
        try persistence.upsertSyncedThreads([fresher])
        try persistence.upsertSyncedThreads([staler])

        #expect(try thread(persistence)?.messageCount == 2)
    }

    /// Found by `SyncSimulationTests` (seed 260): archive, a reply returns the thread to the
    /// Inbox, archive again while the first archive is still retrying. The second press covers
    /// the reply, so it is a new intent, not a duplicate of the first.
    @Test func archiveAgainAfterNewReplyIsNotDedupedAway() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .transportFailure))
        try await perform(.archive, persistence: persistence, queue: queue)

        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"]), ("m2", ["INBOX"])])])
        #expect(try inboxThreadIDs(persistence).contains("thread"))
        try await perform(.archive, persistence: persistence, queue: queue)

        #expect(try persistence.threadLabels(accountID: testAccount.id, threadID: "thread")?.contains("INBOX") == false)
        #expect(try inboxThreadIDs(persistence).contains("thread") == false)
    }

    @Test func intentsAreScopedToTheirAccount() async throws {
        let other = Account(id: "acct-2", email: "other@example.com", displayName: nil, avatarColor: "gray")
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertAccount(other, makeActive: false)
        try persistence.upsertSyncedThread(reconciliationSnapshot(messages: [("m1", ["INBOX"])]))
        try persistence.upsertSyncedThread(reconciliationSnapshot(accountID: other.id, messages: [("m1", ["INBOX"])]))
        let queue = reconciliationQueue(persistence, ScriptedGmailActionService(outcome: .transportFailure))
        try await perform(.archive, persistence: persistence, queue: queue)

        // The same Gmail thread ID in another account must not inherit this account's archive.
        try persistence.upsertSyncedThreads([try read(persistence, [("m1", ["INBOX"])], accountID: other.id)])
        #expect(try persistence.threadProjection(accountID: other.id, mailbox: .inbox).map(\.id).contains("thread"))
        #expect(try inboxThreadIDs(persistence).contains("thread") == false)
    }
}

@Suite struct MailboxPredictorTests {
    @Test func laterIntentWinsConflictingDelta() {
        let labels = MailboxPredictor.predictedLabels(
            confirmedMessageLabels: ["m1": ["INBOX", "STARRED"]],
            intents: [
                MailboxLabelIntent(targetMessageIDs: nil, added: [], removed: ["STARRED"]),
                MailboxLabelIntent(targetMessageIDs: nil, added: ["STARRED"], removed: []),
            ]
        )
        #expect(labels == ["INBOX", "STARRED"])
    }

    @Test func noIntentsReturnsConfirmedUnionExactly() {
        let labels = MailboxPredictor.predictedLabels(
            confirmedMessageLabels: ["m1": ["INBOX"], "m2": ["SENT", "CATEGORY_PERSONAL"]],
            intents: []
        )
        #expect(labels == ["INBOX", "SENT", "CATEGORY_PERSONAL"])
    }

    @Test func applyingTheSameIntentTwiceIsIdempotent() {
        let archive = MailboxLabelIntent(targetMessageIDs: ["m1"], added: [], removed: ["INBOX"])
        let once = MailboxPredictor.predictedLabels(confirmedMessageLabels: ["m1": ["INBOX"]], intents: [archive])
        let twice = MailboxPredictor.predictedLabels(confirmedMessageLabels: ["m1": ["INBOX"]], intents: [archive, archive])
        #expect(once == twice)
        #expect(once.isEmpty)
    }

    @Test func emptyThreadPredictsNoLabels() {
        #expect(MailboxPredictor.predictedLabels(confirmedMessageLabels: [:], intents: []).isEmpty)
    }

    /// Without per-message labels, targeting cannot be honored, so every intent applies.
    @Test func threadLevelFoldAppliesMessageTargetedIntents() {
        let archive = MailboxLabelIntent(targetMessageIDs: ["m1"], added: [], removed: ["INBOX"])
        #expect(MailboxPredictor.predictedLabels(confirmedThreadLabels: ["INBOX", "UNREAD"], intents: [archive]) == ["UNREAD"])
    }

    /// Every action kind's delta, applied to a two-message thread where only m1 was targeted:
    /// batch-modify kinds must leave the untargeted reply alone, thread-level kinds must not.
    @Test(arguments: [
        (NativeActionKind.archive, ["INBOX", "UNREAD"], ["INBOX", "UNREAD"]),
        (.snooze, ["INBOX", "UNREAD"], ["INBOX", "UNREAD"]),
        (.unsnooze, ["UNREAD"], ["INBOX", "UNREAD"]),
        (.markRead, ["INBOX", "UNREAD"], ["INBOX", "UNREAD"]),
        (.markUnread, ["INBOX"], ["INBOX", "UNREAD"]),
        (.trash, ["INBOX", "SPAM"], ["TRASH"]),
        (.untrash, ["TRASH", "SPAM"], ["INBOX"]),
        (.markSpam, ["INBOX", "TRASH"], ["SPAM"]),
        (.unmarkSpam, ["SPAM", "TRASH"], ["INBOX"]),
        (.star, ["INBOX"], ["INBOX", "STARRED"]),
        (.unstar, ["INBOX", "STARRED"], ["INBOX"]),
        (.applyLabel, ["INBOX"], ["INBOX", "Label_1"]),
        (.removeLabel, ["INBOX", "Label_1"], ["INBOX"]),
    ])
    func everyKindReplaysItsGmailDelta(kind: NativeActionKind, before: [String], after: [String]) throws {
        let intent = try #require(MailboxLabelIntent(
            kind: kind,
            payload: NativeUserActionPayload(threadID: "t", messageIDs: ["m1"], until: nil, labelID: "Label_1")
        ))
        let predicted = MailboxPredictor.predictedLabels(
            confirmedMessageLabels: ["m1": Set(before), "reply": Set(before)],
            intents: [intent]
        )
        #expect(predicted == Set(after))
    }

    @Test func sendingChangesNoLabels() {
        #expect(MailboxLabelIntent(kind: .send, payload: NativeUserActionPayload(threadID: "t", messageIDs: [], until: nil)) == nil)
    }

    @Test func sentOnlyThreadIsArchivedButTrashAndSpamAreNot() {
        #expect(MailPersistenceController.isArchived(["SENT"]))
        #expect(MailPersistenceController.isArchived(["INBOX", "SENT"]) == false)
        #expect(MailPersistenceController.isArchived(["TRASH"]) == false)
        #expect(MailPersistenceController.isArchived(["SPAM"]) == false)
    }

    /// Budget: the fold runs inside every sync write transaction, so it must stay far below the
    /// plan's 10 ms writer-lock budget even for long threads with several pending intents. The
    /// fastest of several rounds is compared, so a busy CI machine does not fail the budget.
    @Test func foldStaysWithinPerThreadBudget() {
        let messages = Dictionary(uniqueKeysWithValues: (0..<10).map { ("m\($0)", Set(["INBOX", "UNREAD", "CATEGORY_UPDATES"])) })
        let intents = (0..<5).map { index in
            MailboxLabelIntent(targetMessageIDs: index.isMultiple(of: 2) ? nil : ["m1", "m2"], added: ["STARRED"], removed: ["UNREAD"])
        }
        let iterations = 2_000
        let clock = ContinuousClock()
        let fastestRound = (0..<5).map { _ in
            clock.measure {
                for _ in 0..<iterations {
                    _ = MailboxPredictor.predictedLabels(confirmedMessageLabels: messages, intents: intents)
                }
            }
        }.min() ?? .zero
        let perThread = fastestRound / iterations
        // 20 µs is the release-build requirement; unoptimized debug builds run the same set algebra
        // several times slower and get a proportional ceiling that still catches a complexity
        // regression (e.g. a fetch or re-encode per intent).
        #if DEBUG
        #expect(perThread < .microseconds(100))
        #else
        #expect(perThread < .microseconds(20))
        #endif
    }
}

@Suite struct NetworkPathSnapshotTests {
    /// The action queue reads this synchronously to decide whether a transport failure is
    /// "offline, keep waiting" or "online, Gmail failing"; a stale value spends or saves attempts
    /// wrongly.
    @Test func reflectsTheLatestPathAndStartsOnline() {
        let monitor = ManualReachabilityMonitor()
        let snapshot = NetworkPathSnapshot(monitor: monitor)
        #expect(snapshot.isOnline)

        monitor.send(NetworkPathState(isOnline: false, isExpensive: false, isConstrained: false))
        #expect(snapshot.isOnline == false)
        monitor.send(.unrestricted)
        #expect(snapshot.isOnline)
    }
}

// MARK: - Fixtures

private func reconciliationQueue(
    _ persistence: MailPersistenceController,
    _ gmail: ScriptedGmailActionService
) -> NativeActionQueue {
    NativeActionQueue(persistence: persistence, serviceFactory: { _ in gmail })
}

/// Stages the visible change and its intent in one transaction, as the engine does.
private func stage(
    _ kind: NativeActionKind,
    messageIDs: [String] = ["m1"],
    until: Int64? = nil,
    persistence: MailPersistenceController,
    requestID: UUID = UUID()
) throws -> MailboxIntentStage? {
    try persistence.stageMailboxIntent(
        accountID: testAccount.id,
        kind: kind,
        dedupeKey: "\(kind.rawValue):thread",
        payload: NativeUserActionPayload(threadID: "thread", messageIDs: messageIDs, until: until),
        operationRequestID: requestID
    )
}

/// Mirrors `NativeZenMailEngine.performMailboxAction`: stage, then hand the same request to the
/// queue, which drains it at once.
private func perform(
    _ kind: NativeActionKind,
    until: Int64? = nil,
    persistence: MailPersistenceController,
    queue: NativeActionQueue
) async throws {
    let messageIDs = try persistence.messageIDsForThread(accountID: testAccount.id, threadID: "thread")
    let requestID = UUID()
    guard try stage(kind, messageIDs: messageIDs, until: until, persistence: persistence, requestID: requestID)?
        .didChangeThread == true else { return }
    _ = try await queue.enqueueAndRun(
        kind: kind,
        targetID: "thread",
        dedupeKey: "\(kind.rawValue):thread",
        payload: NativeUserActionPayload(threadID: "thread", messageIDs: messageIDs, until: until),
        account: testAccount,
        requestID: requestID
    )
}

/// A Gmail read happening now: its epoch is taken immediately before, as the sync engine does.
private func read(
    _ persistence: MailPersistenceController,
    _ messages: [(id: String, labels: [String])],
    historyID: String? = nil,
    accountID: String = testAccount.id
) throws -> MailSyncThreadSnapshot {
    var snapshot = reconciliationSnapshot(accountID: accountID, messages: messages, historyID: historyID)
    snapshot.fetchEpoch = try persistence.beginSyncRead()
    return snapshot
}

private func inboxThreadIDs(_ persistence: MailPersistenceController) throws -> Set<String> {
    Set(try persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).map(\.id))
}

private func thread(_ persistence: MailPersistenceController) throws -> MailThread? {
    try persistence.threadProjection(accountID: testAccount.id, threadID: "thread")
}

private func reconciliationDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("sync-reconciliation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func reconciliationSnapshot(
    accountID: String = testAccount.id,
    threadID: String = "thread",
    messages: [(id: String, labels: [String])],
    historyID: String? = nil
) -> MailSyncThreadSnapshot {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    var union: [String] = []
    for message in messages { for label in message.labels where !union.contains(label) { union.append(label) } }
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: threadID,
        historyID: historyID,
        subject: "Reconcile",
        snippet: "Reconcile",
        labels: union,
        categories: [],
        unread: union.contains("UNREAD"),
        starred: union.contains("STARRED"),
        archived: !union.contains("INBOX"),
        lastMessageAt: date,
        messages: messages.enumerated().map { index, message in
            MailSyncMessageSnapshot(
                gmailMessageID: message.id,
                threadID: threadID,
                rfcMessageID: "<\(message.id)@local.test>",
                inReplyTo: nil,
                references: [],
                senderName: "Ada",
                senderEmail: "ada@local.test",
                recipients: [],
                date: date.addingTimeInterval(TimeInterval(index)),
                subject: "Reconcile",
                bodyPreview: "Reconcile",
                bodyHTML: "<p>Reconcile</p>",
                bodyText: "Reconcile",
                sanitizedHTML: "<p>Reconcile</p>",
                labels: message.labels
            )
        },
        attachments: []
    )
}

/// A store in the schema from before the prediction fold, seeded by `seed`.
private func makePreFoldStore(
    at url: URL,
    seed: (NSManagedObjectContext) throws -> Void
) throws -> NSPersistentContainer {
    let model = MailPersistenceController.makeModel()
    let thread = try #require(model.entitiesByName["Thread"])
    thread.properties = thread.properties.filter { $0.name != "confirmedLabels" }
    let action = try #require(model.entitiesByName["UserAction"])
    action.indexes = []
    action.properties = action.properties.filter {
        !["sequence", "awaitingSyncEcho", "acceptedEpoch", "transportFailures"].contains($0.name)
    }
    action.indexes = [NSFetchIndexDescription(
        name: "byStatusExecuteAfter",
        elements: ["status", "executeAfter"].map {
            NSFetchIndexElementDescription(property: action.attributesByName[$0]!, collationType: .binary)
        }
    )]
    let container = NSPersistentContainer(name: "PreFoldSchema", managedObjectModel: model)
    let description = NSPersistentStoreDescription(url: url)
    description.type = NSSQLiteStoreType
    container.persistentStoreDescriptions = [description]
    var loadError: Error?
    container.loadPersistentStores { _, error in loadError = error }
    if let loadError { throw loadError }
    try container.viewContext.performAndWait {
        let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: container.viewContext)
        account.setValue(testAccount.id, forKey: "accountID")
        account.setValue(testAccount.email, forKey: "email")
        account.setValue(true, forKey: "isActive")
        try seed(container.viewContext)
        try container.viewContext.save()
    }
    return container
}

/// A cached Inbox thread; `messageLabels: nil` models rows that predate per-message labels.
private func insertLegacyThread(in context: NSManagedObjectContext, messageLabels: [String]?) throws {
    let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
    thread.setValue(testAccount.id, forKey: "accountID")
    thread.setValue("thread", forKey: "threadID")
    thread.setValue("[\"INBOX\"]", forKey: "labels")
    thread.setValue(true, forKey: "inInbox")
    thread.setValue(Int64(1), forKey: "mailboxIndexVersion")
    let message = NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
    message.setValue(testAccount.id, forKey: "accountID")
    message.setValue("m1", forKey: "gmailMessageID")
    message.setValue("thread", forKey: "threadID")
    message.setValue(messageLabels.map { String(decoding: try! JSONEncoder().encode($0), as: UTF8.self) }, forKey: "labels")
    thread.setValue(NSSet(object: message), forKey: "messages")
}

private func insertLegacyAction(_ kind: NativeActionKind, status: ActionStatus, in context: NSManagedObjectContext) throws {
    let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
    action.setValue(UUID().uuidString, forKey: "actionID")
    action.setValue(testAccount.id, forKey: "accountID")
    action.setValue(kind.rawValue, forKey: "kind")
    action.setValue("thread", forKey: "targetID")
    action.setValue(status.rawValue, forKey: "status")
    action.setValue("\(kind.rawValue):thread", forKey: "dedupeKey")
    action.setValue(String(decoding: try JSONEncoder().encode(
        NativeUserActionPayload(threadID: "thread", messageIDs: ["m1"], until: nil)
    ), as: UTF8.self), forKey: "payload")
}

private actor ScriptedGmailActionService: NativeGmailActionService {
    enum Outcome: Sendable { case succeed, transportFailure, rejected, rateLimited, cancelled }

    private var outcome: Outcome

    init(outcome: Outcome) { self.outcome = outcome }

    func setOutcome(_ outcome: Outcome) { self.outcome = outcome }

    func batchModifyMessages(ids: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        try respond()
    }

    func trashThread(id: String) async throws { try respond() }
    func untrashThread(id: String) async throws { try respond() }
    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        try respond()
    }

    private func respond() throws {
        switch outcome {
        case .succeed: return
        case .transportFailure: throw GmailServiceError.transportFailed("URLError")
        case .rejected: throw NSError(domain: "ScriptedGmail", code: 400)
        case .rateLimited:
            throw GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: .retryAfter(nil), statusCode: 429, summary: "status=429"
            ))
        case .cancelled: throw CancellationError()
        }
    }
}

private final class ManualReachabilityMonitor: NetworkReachabilityMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable (NetworkPathState) -> Void)?

    func start(_ onChange: @escaping @Sendable (NetworkPathState) -> Void) {
        lock.withLock { self.onChange = onChange }
    }

    func cancel() {}

    func send(_ state: NetworkPathState) {
        lock.withLock { onChange }?(state)
    }
}

private final class ReconciliationClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { value } }

    func advance(hours: Double) {
        lock.withLock { value = value.addingTimeInterval(hours * 3_600) }
    }
}

private final class ReconciliationEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [EngineEvent] = []

    func record(_ event: EngineEvent) { lock.withLock { storage.append(event) } }

    var events: [EngineEvent] { lock.withLock { storage } }
}
