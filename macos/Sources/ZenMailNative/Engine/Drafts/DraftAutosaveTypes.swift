// SPDX-License-Identifier: MIT

import Foundation

struct DraftAutosaveKey: Hashable, Sendable {
    let accountID: String
    let draftID: String
}

struct DraftRecoveryCursor: Equatable, Sendable {
    let priority: Int
    let createdAt: Date
    let draftID: String

    init(_ draft: DraftRecord) {
        if draft.syncState == .tombstoned {
            priority = 0
        } else if [.creating, .createUncertain, .deletePending].contains(draft.syncState) {
            priority = 1
        } else {
            priority = 2
        }
        createdAt = draft.createdAt
        draftID = draft.draftID
    }
}

enum DraftRecoveryKind: Equatable, Sendable {
    case ordinary
    case tombstoned
    case deletePending

    init(_ draft: DraftRecord) {
        switch draft.syncState {
        case .tombstoned:
            self = .tombstoned
        case .deletePending:
            self = .deletePending
        default:
            self = .ordinary
        }
    }

    var isTerminal: Bool {
        self == .tombstoned || self == .deletePending
    }
}

struct DraftRecoveryExecutionToken: Equatable, Sendable {
    let key: DraftAutosaveKey
    let kind: DraftRecoveryKind
    let generation: UInt64?
    let barrier: DraftAutosaveFenceReason?
}

enum DraftEditorSlot: Hashable, Sendable {
    case compose
    case reply(threadID: String, mode: DraftMode, targetMessageID: MailMessage.ID?)
}

/// Immediate UI projection of a locally retained reply. Durable content still
/// belongs to `DraftRecord`; this small value lets the conversation and thread
/// list acknowledge the draft synchronously while autosave flushes.
struct CollapsedReplyDraft: Equatable, Sendable {
    let accountID: Account.ID
    let draftID: String
    let slot: DraftEditorSlot
    let threadID: MailThread.ID
    let targetMessageID: MailMessage.ID
    let mode: DraftMode
    let recipientSummary: String
    let preview: String

    var replyMode: ReplyMode {
        mode == .replyAll ? .replyAll : .reply
    }

    var markerTitle: String {
        recipientSummary.isEmpty ? "Draft" : "Draft to \(recipientSummary)"
    }
}

struct DraftAutosaveSession: Equatable, Hashable, Sendable {
    let key: DraftAutosaveKey
    let slot: DraftEditorSlot
    let sessionID: UUID
    let generation: UInt64
}

enum DraftAutosaveBeginResult: Equatable, Sendable {
    case opened(DraftAutosaveSession)
    case alreadyOpen(DraftAutosaveSession)
    case terminal
    case unavailable
}

struct DraftAutosaveSnapshot: Equatable, Sendable {
    let request: DraftSaveRequest
    let revision: UInt64
}

struct DraftAutosaveLocalMeasurement: Equatable, Sendable {
    let scheduledDeadlineMilliseconds: Int64
    let startedAtMilliseconds: Int64
    let completedAtMilliseconds: Int64
    let succeeded: Bool

    var wakeLatencyMilliseconds: Int64 {
        max(0, startedAtMilliseconds - scheduledDeadlineMilliseconds)
    }

    var writeLatencyMilliseconds: Int64 {
        max(0, completedAtMilliseconds - startedAtMilliseconds)
    }
}

enum DraftAutosaveFenceReason: Equatable, Sendable {
    case send
    case delete
    case accountSwitch
}

enum DraftAutosaveRetirementReason: Equatable, Sendable {
    case send
    case delete
}

enum DraftAutosaveStatus: Equatable, Sendable {
    case localSaveFailed
    case localSaveRecovered
    case remoteSave(Bool)
}

enum DraftAutosaveLocalFlushResult: Equatable, Sendable {
    case durable(sequence: UInt64)
    case failed(sequence: UInt64)
    case noSnapshot
    case inactive
}

protocol DraftAutosaveScheduling: Sendable {
    func nowMilliseconds() async -> Int64
    func sleep(untilMilliseconds deadline: Int64) async throws
}

struct ContinuousDraftAutosaveScheduler: DraftAutosaveScheduling {
    private let originNanoseconds = DispatchTime.now().uptimeNanoseconds

    func nowMilliseconds() async -> Int64 {
        let elapsed = DispatchTime.now().uptimeNanoseconds &- originNanoseconds
        return Int64(clamping: elapsed / 1_000_000)
    }

    func sleep(untilMilliseconds deadline: Int64) async throws {
        let now = await nowMilliseconds()
        guard deadline > now else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(for: .milliseconds(deadline - now))
    }
}

enum DraftDirectOperationTaskContext {
    @TaskLocal static var ownerID: UUID?
}
