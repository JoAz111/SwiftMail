// SPDX-License-Identifier: MIT
//
// Deterministic simulation of the sync engine, in the style of networked-game prediction tests.
// A seeded generator interleaves user actions (staged exactly as the engine stages them), Gmail
// outcomes (accept, transport failure, reject), sync reads whose epoch, fetch, and commit happen at
// different times and out of order, changes from another device, new replies, and app restarts,
// against the real persistence and action queue. After every step the user's last decision on each
// label must still be visible unless Gmail refused it or later changed that label itself, and the
// visible labels must equal the fold. At quiescence local state must converge to Gmail exactly.
// A failure prints its seed and step log so one seed reproduces it.

import CoreData
import Foundation
import Testing
@testable import SwiftMail

@Suite(.serialized)
struct SyncSimulationTests {
    /// Default per the plan; `SWIFTMAIL_SIM_SEEDS=N` runs a deeper sweep.
    static let seeds = 0..<(ProcessInfo.processInfo.environment["SWIFTMAIL_SIM_SEEDS"].flatMap(Int.init) ?? 1_000)
    static let stepsPerSeed = 40

    @Test func randomInterleavingsNeverRubberBandAndAlwaysConverge() async throws {
        for seed in Self.seeds {
            var simulation = try SyncSimulation(seed: UInt64(seed))
            defer { simulation.tearDown() }
            do {
                for _ in 0..<Self.stepsPerSeed {
                    try await simulation.step()
                    try simulation.checkInvariants()
                }
                try await simulation.quiesce()
                try simulation.checkConvergence()
            } catch let failure as SimulationFailure {
                Issue.record("seed \(seed): \(failure.message)\n\(simulation.log.joined(separator: "\n"))")
                return
            }
        }
    }
}

private struct SimulationFailure: Error {
    let message: String
}

/// SplitMix64: tiny, fast, and stable across platforms, so a seed always replays identically.
private struct SimulationRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
    mutating func pick<T>(_ values: [T]) -> T { values[below(values.count)] }
}

/// Gmail's authoritative per-message labels for one thread, with Gmail's monotonic history ID.
private final class FakeGmailMailbox: @unchecked Sendable {
    enum Outcome { case succeed, transportFailure, reject }

    private let lock = NSLock()
    private var messages: [(id: String, labels: Set<String>)] = [("m1", ["INBOX", "UNREAD"])]
    private var historyID = 100
    /// Gmail's history log: one record per change, in the shape `history.list` returns.
    private var log: [(id: Int, record: [String: Any])] = []
    /// Gmail's per-message labels after each history ID, for checking what the cache claims.
    private var states: [Int: [String: Set<String>]] = [100: ["m1": ["INBOX", "UNREAD"]]]
    private var random: SimulationRandom
    var forcedOutcome: Outcome?

    init(seed: UInt64) { random = SimulationRandom(seed: seed ^ 0xA5A5_A5A5) }

    /// What a Gmail thread read returns right now.
    func read() -> (messages: [(id: String, labels: [String])], historyID: String) {
        lock.withLock { (messages: messages.map { (id: $0.id, labels: $0.labels.sorted()) }, historyID: "\(historyID)") }
    }

    func union() -> Set<String> {
        lock.withLock { messages.reduce(into: Set<String>()) { $0.formUnion($1.labels) } }
    }

    /// Another device adds or removes one label on one message.
    func changeLabel(messageIndex: Int, label: String, add: Bool) {
        lock.withLock {
            let index = messageIndex % messages.count
            let before = messages
            if add { messages[index].labels.insert(label) } else { messages[index].labels.remove(label) }
            recordLabelChanges(from: before)
        }
    }

    /// A reply arrives.
    func addMessage(id: String, labels: Set<String>) {
        lock.withLock {
            messages.append((id, labels))
            historyID += 1
            states[historyID] = currentState()
            log.append((historyID, [
                "id": "\(historyID)",
                "messagesAdded": [["message": ["id": id, "threadId": "thread"]]],
            ]))
        }
    }

    /// What `history.list` from `cursor` returns right now: the records after it and the page's
    /// history ID.
    func history(after cursor: Int) -> (records: [[String: Any]], historyID: Int) {
        lock.withLock { (log.filter { $0.id > cursor }.map(\.record), historyID) }
    }

    /// Gmail's per-message labels as of `historyID`, or `nil` if it never existed.
    func state(at historyID: Int) -> [String: Set<String>]? {
        lock.withLock { states[historyID] }
    }

    private func currentState() -> [String: Set<String>] {
        Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0.labels) })
    }

    /// Logs the label differences since `before` as one history record, as Gmail does.
    private func recordLabelChanges(from before: [(id: String, labels: Set<String>)]) {
        historyID += 1
        var added: [[String: Any]] = []
        var removed: [[String: Any]] = []
        for (old, new) in zip(before, messages) {
            let message: [String: Any] = ["id": new.id, "threadId": "thread"]
            let gained = new.labels.subtracting(old.labels)
            let lost = old.labels.subtracting(new.labels)
            if !gained.isEmpty { added.append(["message": message, "labelIds": gained.sorted()]) }
            if !lost.isEmpty { removed.append(["message": message, "labelIds": lost.sorted()]) }
        }
        states[historyID] = currentState()
        var record: [String: Any] = ["id": "\(historyID)"]
        if !added.isEmpty { record["labelsAdded"] = added }
        if !removed.isEmpty { record["labelsRemoved"] = removed }
        log.append((historyID, record))
    }

    /// Draws the result of one Gmail call; a success applies the mutation atomically.
    func call(messageIDs: [String]?, add: [String], remove: [String]) throws {
        try lock.withLock {
            let outcome = forcedOutcome ?? {
                let roll = random.below(100)
                return roll < 55 ? .succeed : roll < 85 ? .transportFailure : .reject
            }()
            switch outcome {
            case .succeed:
                let before = messages
                for index in messages.indices where messageIDs?.contains(messages[index].id) ?? true {
                    messages[index].labels.subtract(remove)
                    messages[index].labels.formUnion(add)
                }
                recordLabelChanges(from: before)
            case .transportFailure:
                throw GmailServiceError.transportFailed("URLError")
            case .reject:
                throw NSError(domain: "FakeGmail", code: 400)
            }
        }
    }
}

/// Gmail's thread-level and batch calls against the fake mailbox.
private struct FakeGmailActionService: NativeGmailActionService {
    let mailbox: FakeGmailMailbox

    func batchModifyMessages(ids: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        try mailbox.call(messageIDs: ids, add: addLabelIDs, remove: removeLabelIDs)
    }

    func trashThread(id: String) async throws {
        try mailbox.call(messageIDs: nil, add: ["TRASH"], remove: ["INBOX", "SPAM"])
    }

    func untrashThread(id: String) async throws {
        try mailbox.call(messageIDs: nil, add: [], remove: ["TRASH"])
    }

    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        try mailbox.call(messageIDs: nil, add: addLabelIDs, remove: removeLabelIDs)
    }
}

private final class SimulationClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

/// A sync read in flight: its epoch is taken first, the Gmail fetch happens later, the commit later
/// still, and other reads may overtake it at any point.
private struct InFlightRead {
    let epoch: Int64
    /// A `history.list` read (applied as label deltas) rather than a thread read.
    let isHistory: Bool
    var fetched: (messages: [(id: String, labels: [String])], historyID: String)?
    var history: (records: [[String: Any]], historyID: Int)?
}

private struct SyncSimulation {
    private static let threadID = "thread"
    private static let customLabel = "Label_1"
    /// A second account holding the same Gmail thread ID; nothing ever acts on it.
    private static let bystander = Account(id: "sim-bystander", email: "b@example.com", displayName: nil, avatarColor: "gray")
    private static let bystanderLabels = ["IMPORTANT", "INBOX", "UNREAD"]

    private var random: SimulationRandom
    private let directory: URL
    private let storeURL: URL
    private let gmail: FakeGmailMailbox
    private let clock = SimulationClock()
    private var persistence: MailPersistenceController
    private var queue: NativeActionQueue
    private var inFlightReads: [InFlightRead] = []
    /// The account's history cursor: the newest history page committed so far.
    private var historyCursor = 100
    /// Newest history ID the cache has confirmed for the thread; it may never go backwards.
    private var confirmedHistoryHighWater = 100
    private var nextMessage = 2
    /// The user's latest decision per label, independent of the implementation: the oracle for
    /// rubber-banding. A decision stops binding only when Gmail rejects it or when Gmail's own
    /// state for that label changes afterwards (another device, or a reply carrying the label).
    private var decisions: [String: (actionID: String, intent: MailboxLabelIntent)] = [:]
    private(set) var log: [String] = []

    init(seed: UInt64) throws {
        random = SimulationRandom(seed: seed)
        gmail = FakeGmailMailbox(seed: seed)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-simulation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storeURL = directory.appendingPathComponent("SwiftMail.sqlite")
        persistence = try MailPersistenceController(storeURL: storeURL)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertAccount(Self.bystander, makeActive: false)
        queue = Self.makeQueue(persistence, gmail, clock)
        let initial = gmail.read()
        var snapshot = Self.snapshot(accountID: testAccount.id, initial.messages, historyID: initial.historyID)
        snapshot.fetchEpoch = try persistence.beginSyncRead()
        try persistence.upsertSyncedThreads([
            snapshot,
            Self.snapshot(accountID: Self.bystander.id, [("m1", Self.bystanderLabels)], historyID: "7"),
        ])
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func makeQueue(
        _ persistence: MailPersistenceController,
        _ gmail: FakeGmailMailbox,
        _ clock: SimulationClock
    ) -> NativeActionQueue {
        NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in FakeGmailActionService(mailbox: gmail) },
            now: { clock.now }
        )
    }

    mutating func step() async throws {
        switch random.below(100) {
        // Reads have three phases and die on restart, so they get enough steps to actually commit.
        case 0..<25: try await userAction()
        case 25..<35:
            clock.advance(600)
            log.append("drain")
            await queue.drainReadyActions(account: testAccount)
        case 35..<47: try beginRead()
        case 47..<61: fetchRead()
        case 61..<77: try commitRead()
        case 77..<87: remoteChange()
        case 87..<94: newReply()
        default: try restart()
        }
    }

    // MARK: Steps

    /// `NativeSwiftMailEngine.performMailboxAction`: stage the visible change with its intent, then
    /// hand the same request to the queue, which drains it at once.
    private mutating func userAction() async throws {
        let kind = random.pick([
            NativeActionKind.archive, .markRead, .markUnread, .star, .unstar, .trash, .untrash,
            .markSpam, .unmarkSpam, .applyLabel, .removeLabel, .snooze,
        ])
        let labelID = kind == .applyLabel || kind == .removeLabel ? Self.customLabel : nil
        let messageIDs = try persistence.messageIDsForThread(accountID: testAccount.id, threadID: Self.threadID)
        let payload = NativeUserActionPayload(
            threadID: Self.threadID,
            messageIDs: messageIDs,
            until: kind == .snooze ? 2_000_000_000 : nil,
            labelID: labelID
        )
        let dedupeKey = [kind.rawValue, Self.threadID, labelID].compactMap { $0 }.joined(separator: ":")
        let requestID = UUID()
        let stage = try persistence.stageMailboxIntent(
            accountID: testAccount.id,
            kind: kind,
            dedupeKey: dedupeKey,
            payload: payload,
            operationRequestID: requestID
        )
        log.append("user \(kind.rawValue) changed=\(stage?.didChangeThread ?? false)")
        guard stage?.didChangeThread == true, let action = stage?.action else { return }
        _ = try await queue.enqueueAndRun(
            kind: kind,
            targetID: Self.threadID,
            dedupeKey: dedupeKey,
            payload: payload,
            account: testAccount,
            requestID: requestID
        )
        if let intent = MailboxLabelIntent(kind: kind, payload: payload) {
            for label in intent.added.union(intent.removed) {
                decisions[label] = (action.actionID, intent)
            }
        }
    }

    private mutating func beginRead() throws {
        let epoch = try persistence.beginSyncRead()
        let isHistory = random.below(2) == 0
        inFlightReads.append(InFlightRead(epoch: epoch, isHistory: isHistory))
        log.append("\(isHistory ? "history" : "thread") read epoch=\(epoch) begins")
    }

    private mutating func fetchRead() {
        guard let index = inFlightReads.indices.filter({
            inFlightReads[$0].fetched == nil && inFlightReads[$0].history == nil
        }).randomElement(using: &random) else { return }
        if inFlightReads[index].isHistory {
            let history = gmail.history(after: historyCursor)
            inFlightReads[index].history = history
            log.append("history read epoch=\(inFlightReads[index].epoch) fetches \(history.records.count) records after \(historyCursor) to \(history.historyID)")
        } else {
            let fetched = gmail.read()
            inFlightReads[index].fetched = fetched
            log.append("thread read epoch=\(inFlightReads[index].epoch) fetches history=\(fetched.historyID) \(gmail.union().sorted())")
        }
    }

    private mutating func commitRead() throws {
        guard let index = inFlightReads.indices.filter({
            inFlightReads[$0].fetched != nil || inFlightReads[$0].history != nil
        }).randomElement(using: &random) else { return }
        let read = inFlightReads.remove(at: index)
        if let history = read.history {
            try commitHistory(history, epoch: read.epoch)
        } else if let fetched = read.fetched {
            var snapshot = Self.snapshot(accountID: testAccount.id, fetched.messages, historyID: fetched.historyID)
            snapshot.fetchEpoch = read.epoch
            try persistence.upsertSyncedThreads([snapshot])
            log.append("thread read epoch=\(read.epoch) commits")
        }
    }

    /// The incremental sync path: parse the page as the engine does, apply label deltas, and fetch
    /// the thread when the records need it.
    private mutating func commitHistory(_ history: (records: [[String: Any]], historyID: Int), epoch: Int64) throws {
        let page = try decodeHistoryPage(historyID: "\(history.historyID)", nextPageToken: nil, history: history.records)
        let work = NativeMailSyncEngine.historyWork(from: page, threadIDs: Set(page.changedThreadIDs))
        let applied = try persistence.applyHistoryLabelDeltas(
            accountID: testAccount.id,
            work.labelDeltas,
            fetchEpoch: epoch
        )
        var note = "history read epoch=\(epoch) commits \(work.labelDeltas.count) deltas"
        if !work.threadsToFetch.isEmpty || !applied.threadsNeedingFetch.isEmpty {
            let fetchEpoch = try persistence.beginSyncRead()
            let fetched = gmail.read()
            var snapshot = Self.snapshot(accountID: testAccount.id, fetched.messages, historyID: fetched.historyID)
            snapshot.fetchEpoch = fetchEpoch
            try persistence.upsertSyncedThreads([snapshot])
            note += " + thread fetch history=\(fetched.historyID)"
        }
        historyCursor = max(historyCursor, history.historyID)
        log.append(note)
    }

    private mutating func remoteChange() {
        let label = random.pick(["INBOX", "UNREAD", "STARRED", "SPAM", Self.customLabel])
        let add = random.below(2) == 0
        gmail.changeLabel(messageIndex: random.below(8), label: label, add: add)
        decisions[label] = nil
        log.append("other device \(add ? "+" : "-")\(label)")
    }

    private mutating func newReply() {
        let id = "m\(nextMessage)"
        nextMessage += 1
        gmail.addMessage(id: id, labels: ["INBOX", "UNREAD"])
        decisions["INBOX"] = nil
        decisions["UNREAD"] = nil
        log.append("reply \(id) arrives")
    }

    /// Relaunch: in-flight reads die with the process; durable intents survive.
    private mutating func restart() throws {
        inFlightReads.removeAll()
        persistence = try MailPersistenceController(storeURL: storeURL)
        try persistence.resetRunningActionsToPending()
        queue = Self.makeQueue(persistence, gmail, clock)
        log.append("restart")
    }

    /// Every action resolves and one fresh read commits, as after a quiet period online.
    mutating func quiesce() async throws {
        gmail.forcedOutcome = .succeed
        for _ in 0..<20 {
            clock.advance(600)
            await queue.drainReadyActions(account: testAccount)
        }
        inFlightReads.removeAll()
        let epoch = try persistence.beginSyncRead()
        let fetched = gmail.read()
        var snapshot = Self.snapshot(accountID: testAccount.id, fetched.messages, historyID: fetched.historyID)
        snapshot.fetchEpoch = epoch
        try persistence.upsertSyncedThreads([snapshot])
        log.append("quiesce")
    }

    // MARK: Invariants

    mutating func checkInvariants() throws {
        let state = try localState(accountID: testAccount.id)
        if let storedHistoryID = state.historyID {
            guard storedHistoryID >= confirmedHistoryHighWater else {
                throw SimulationFailure(message: "confirmed history went backwards: \(confirmedHistoryHighWater) -> \(storedHistoryID)")
            }
            confirmedHistoryHighWater = storedHistoryID
        }
        // What the cache calls confirmed must be exactly what Gmail had at the history ID the cache
        // claims; a stale read or history record applied over newer state breaks this.
        if let storedHistoryID = state.historyID, let gmailState = gmail.state(at: storedHistoryID),
           state.confirmed != gmailState {
            throw SimulationFailure(message: "confirmed \(state.confirmed) is not Gmail's state at \(storedHistoryID): \(gmailState)")
        }
        // The user's last decision on each label stays visible unless Gmail refused it or Gmail's
        // state for that label changed afterwards.
        let allMessages = Set(state.confirmed.keys)
        for (label, decision) in decisions where state.statuses[decision.actionID] != ActionStatus.failedPermanent.rawValue {
            if decision.intent.added.contains(label), !state.threadLabels.contains(label) {
                throw SimulationFailure(message: "rubber-band: user's +\(label) undone, visible \(state.threadLabels.sorted())")
            }
            let coversThread = decision.intent.targetMessageIDs.map { allMessages.isSubset(of: $0) } ?? true
            if decision.intent.removed.contains(label), coversThread, state.threadLabels.contains(label) {
                throw SimulationFailure(message: "rubber-band: user's -\(label) undone, visible \(state.threadLabels.sorted())")
            }
        }
        // Every write path leaves the visible labels equal to the fold (none bypasses recompute).
        let expected = MailboxPredictor.predictedLabels(confirmedMessageLabels: state.confirmed, intents: state.intents)
        guard state.threadLabels == expected else {
            throw SimulationFailure(message: "visible \(state.threadLabels.sorted()) != fold \(expected.sorted())")
        }
        // The same thread ID in another account never moves.
        let bystander = try localState(accountID: Self.bystander.id)
        guard bystander.threadLabels == Set(Self.bystanderLabels), bystander.intents.isEmpty else {
            throw SimulationFailure(message: "bystander account changed: \(bystander.threadLabels.sorted())")
        }
    }

    func checkConvergence() throws {
        let state = try localState(accountID: testAccount.id)
        guard state.intents.isEmpty else {
            throw SimulationFailure(message: "\(state.intents.count) intents unresolved after quiescence")
        }
        guard state.threadLabels == gmail.union() else {
            throw SimulationFailure(message: "local \(state.threadLabels.sorted()) != gmail \(gmail.union().sorted())")
        }
    }

    /// Reads committed state through a fresh context so no cached object can mask a write. Intents
    /// are built with the same `MailboxLabelIntent(kind:payload:)` the app uses.
    private func localState(accountID: String) throws -> (
        threadLabels: Set<String>,
        confirmed: [String: Set<String>],
        intents: [MailboxLabelIntent],
        statuses: [String: String],
        historyID: Int?
    ) {
        let context = persistence.container.newBackgroundContext()
        return try context.performAndWait {
            func labels(_ object: NSManagedObject) -> Set<String> {
                let data = (object.value(forKey: "labels") as? String ?? "[]").data(using: .utf8) ?? Data()
                return Set((try? JSONDecoder().decode([String].self, from: data)) ?? [])
            }
            let scoped = NSPredicate(format: "accountID == %@ AND threadID == %@", accountID, Self.threadID)
            let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            threadRequest.predicate = scoped
            guard let thread = try context.fetch(threadRequest).first else {
                throw SimulationFailure(message: "thread row disappeared")
            }
            let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
            messageRequest.predicate = scoped
            let confirmed = Dictionary(uniqueKeysWithValues: try context.fetch(messageRequest).map {
                ($0.value(forKey: "gmailMessageID") as? String ?? "", labels($0))
            })
            let actionRequest = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            actionRequest.predicate = NSPredicate(format: "accountID == %@", accountID)
            actionRequest.sortDescriptors = [
                NSSortDescriptor(key: "sequence", ascending: true),
                NSSortDescriptor(key: "createdAt", ascending: true),
                NSSortDescriptor(key: "actionID", ascending: true),
            ]
            let actions = try context.fetch(actionRequest)
            let statuses = Dictionary(uniqueKeysWithValues: actions.map {
                ($0.value(forKey: "actionID") as? String ?? "", $0.value(forKey: "status") as? String ?? "")
            })
            let intents = actions.compactMap { action -> MailboxLabelIntent? in
                let status = action.value(forKey: "status") as? String ?? ""
                guard ["pending", "running", "retrying"].contains(status)
                        || action.value(forKey: "awaitingSyncEcho") as? Bool == true,
                      let kind = NativeActionKind(rawValue: action.value(forKey: "kind") as? String ?? ""),
                      let payloadData = (action.value(forKey: "payload") as? String)?.data(using: .utf8),
                      let payload = try? JSONDecoder().decode(NativeUserActionPayload.self, from: payloadData)
                else { return nil }
                return MailboxLabelIntent(kind: kind, payload: payload)
            }
            return (labels(thread), confirmed, intents, statuses, (thread.value(forKey: "historyID") as? String).flatMap(Int.init))
        }
    }

    private static func snapshot(
        accountID: String,
        _ messages: [(id: String, labels: [String])],
        historyID: String
    ) -> MailSyncThreadSnapshot {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        return MailSyncThreadSnapshot(
            accountID: accountID,
            threadID: threadID,
            historyID: historyID,
            subject: "Simulated",
            snippet: "Simulated",
            labels: Array(messages.reduce(into: Set<String>()) { $0.formUnion($1.labels) }).sorted(),
            categories: [],
            unread: false,
            starred: false,
            archived: false,
            lastMessageAt: date,
            messages: messages.enumerated().map { index, message in
                MailSyncMessageSnapshot(
                    gmailMessageID: message.id,
                    threadID: threadID,
                    rfcMessageID: nil,
                    inReplyTo: nil,
                    references: [],
                    senderName: nil,
                    senderEmail: "sim@local.test",
                    recipients: [],
                    date: date.addingTimeInterval(TimeInterval(index)),
                    subject: "Simulated",
                    bodyPreview: "Simulated",
                    bodyHTML: "",
                    bodyText: nil,
                    sanitizedHTML: "",
                    labels: message.labels
                )
            },
            attachments: []
        )
    }
}

extension SimulationRandom: RandomNumberGenerator {}
