// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

struct DraftEditorClosePlan: Equatable, Sendable {
    let latestSnapshot: DraftAutosaveSnapshot?
    let deleteDurableDraft: Bool
}

struct DraftEditorLifecycleIdentity: Equatable, Sendable {
    let accountID: String
    let draftID: String
    let slot: DraftEditorSlot
}

enum DraftEditorLifecycleLocalBoundaryResult: Equatable, Sendable {
    case durable(
        identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot?,
        sequence: UInt64
    )
    case noSnapshot(identity: DraftEditorLifecycleIdentity)
    case retired(identity: DraftEditorLifecycleIdentity)
    case recovery(
        identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot
    )
    case blocked(identity: DraftEditorLifecycleIdentity)
}

enum DraftEditorLifecycleRestoreResult: Equatable, Sendable {
    case persisted(MailDraftRestoreResult)
    case retained(DraftAutosaveSnapshot)
    case blocked
}

@MainActor
struct DraftEditorLifecycleOperations {
    let begin: (String, String, DraftEditorSlot, Bool) async -> DraftAutosaveBeginResult
    let stage: (DraftAutosaveSnapshot, DraftAutosaveSession) async -> Bool
    let flush: (DraftAutosaveSession) async -> DraftAutosaveLocalFlushResult
    let restore: (String, String) async -> MailDraftRestoreResult
    let retire: (DraftAutosaveSession, DraftAutosaveRetirementReason) async -> Bool
    let delete: (String, String) async -> Void
}

@MainActor
struct DraftEditorLifecycleTeardown {
    let localBoundary: Task<DraftEditorLifecycleLocalBoundaryResult, Never>
    let remoteCleanup: Task<Void, Never>?
}

@MainActor
enum DraftEditorLifecycleOrchestrator {
    static func freshIdentity(
        accountID: String,
        slot: DraftEditorSlot,
        prefix: String,
        uuid: UUID = UUID()
    ) -> DraftEditorLifecycleIdentity {
        DraftEditorLifecycleIdentity(
            accountID: accountID,
            draftID: "\(prefix):\(uuid.uuidString.lowercased())",
            slot: slot
        )
    }

    static func begin(
        identity: DraftEditorLifecycleIdentity,
        takeover: Bool,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        operations: DraftEditorLifecycleOperations
    ) -> Task<DraftAutosaveSession?, Never> {
        Task { @MainActor in
            _ = await predecessor?.value
            switch await operations.begin(
                identity.accountID,
                identity.draftID,
                identity.slot,
                takeover
            ) {
            case .opened(let session), .alreadyOpen(let session):
                return session.key == DraftAutosaveKey(
                    accountID: identity.accountID,
                    draftID: identity.draftID
                ) ? session : nil
            case .terminal, .unavailable:
                return nil
            }
        }
    }

    static func stage(
        _ snapshot: DraftAutosaveSnapshot,
        in sessionTask: Task<DraftAutosaveSession?, Never>,
        operations: DraftEditorLifecycleOperations
    ) -> Task<Bool, Never> {
        Task { @MainActor in
            guard let session = await sessionTask.value,
                  session.key.draftID == snapshot.request.draftID else { return false }
            return await operations.stage(snapshot, session)
        }
    }

    static func restore(
        identity: DraftEditorLifecycleIdentity,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        operations: DraftEditorLifecycleOperations
    ) -> Task<DraftEditorLifecycleRestoreResult, Never> {
        Task { @MainActor in
            if let boundary = await predecessor?.value {
                switch boundary {
                case .recovery(let predecessorIdentity, let snapshot)
                    where predecessorIdentity == identity:
                    return .retained(snapshot)
                case .blocked(let predecessorIdentity) where predecessorIdentity == identity:
                    return .blocked
                case .retired(let predecessorIdentity) where predecessorIdentity == identity:
                    return .blocked
                default:
                    break
                }
            }
            return .persisted(await operations.restore(identity.draftID, identity.accountID))
        }
    }

    static func cleanupDiscardStaging(
        identity: DraftEditorLifecycleIdentity?,
        after localBoundary: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        cleanup: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            guard let identity,
                  await localBoundary?.value == .retired(identity: identity)
            else { return }
            await cleanup()
        }
    }

    static func close(
        plan: DraftEditorClosePlan,
        identity: DraftEditorLifecycleIdentity,
        sessionTask: Task<DraftAutosaveSession?, Never>?,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        operations: DraftEditorLifecycleOperations
    ) -> DraftEditorLifecycleTeardown {
        let localBoundary = Task<DraftEditorLifecycleLocalBoundaryResult, Never> { @MainActor in
            _ = await predecessor?.value
            guard !Task.isCancelled else {
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
            guard let session = await sessionTask?.value else {
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
            if let snapshot = plan.latestSnapshot {
                guard await operations.stage(snapshot, session) else {
                    return await retryAfterTakeover(plan: plan, identity: identity, operations: operations)
                }
            }
            guard !Task.isCancelled else {
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
            let flushResult = await operations.flush(session)
            if let boundary = validBoundary(
                for: flushResult,
                identity: identity,
                snapshot: plan.latestSnapshot
            ) {
                return await finish(
                    boundary, plan: plan, identity: identity, session: session, operations: operations
                )
            }
            switch flushResult {
            case .failed:
                guard !Task.isCancelled else {
                    return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
                }
                let retryResult = await operations.flush(session)
                guard let boundary = validBoundary(
                    for: retryResult,
                    identity: identity,
                    snapshot: plan.latestSnapshot
                ) else { return recoveryResult(for: identity, snapshot: plan.latestSnapshot) }
                return await finish(
                    boundary, plan: plan, identity: identity, session: session, operations: operations
                )
            case .inactive, .noSnapshot:
                return await retryAfterTakeover(plan: plan, identity: identity, operations: operations)
            case .durable:
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
        }
        let remoteCleanup: Task<Void, Never>? = plan.deleteDurableDraft
            ? Task { @MainActor in
                guard await localBoundary.value == .retired(identity: identity) else { return }
                await operations.delete(identity.draftID, identity.accountID)
            }
            : nil
        return DraftEditorLifecycleTeardown(localBoundary: localBoundary, remoteCleanup: remoteCleanup)
    }

    private static func retryAfterTakeover(
        plan: DraftEditorClosePlan,
        identity: DraftEditorLifecycleIdentity,
        operations: DraftEditorLifecycleOperations
    ) async -> DraftEditorLifecycleLocalBoundaryResult {
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        let session: DraftAutosaveSession
        switch await operations.begin(
            identity.accountID,
            identity.draftID,
            identity.slot,
            true
        ) {
        case .opened(let opened), .alreadyOpen(let opened):
            session = opened
        case .terminal, .unavailable:
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        guard session.key == DraftAutosaveKey(
            accountID: identity.accountID,
            draftID: identity.draftID
        ) else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        if let snapshot = plan.latestSnapshot {
            guard await operations.stage(snapshot, session) else {
                return .recovery(identity: identity, snapshot: snapshot)
            }
        }
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        let flushResult = await operations.flush(session)
        guard let boundary = validBoundary(
            for: flushResult,
            identity: identity,
            snapshot: plan.latestSnapshot
        ) else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        return await finish(
            boundary,
            plan: plan,
            identity: identity,
            session: session,
            operations: operations
        )
    }

    private static func validBoundary(
        for flushResult: DraftAutosaveLocalFlushResult,
        identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot?
    ) -> DraftEditorLifecycleLocalBoundaryResult? {
        switch flushResult {
        case .durable(let sequence):
            return .durable(
                identity: identity,
                snapshot: snapshot,
                sequence: sequence
            )
        case .noSnapshot where snapshot == nil:
            return .noSnapshot(identity: identity)
        case .noSnapshot, .failed, .inactive:
            return nil
        }
    }

    private static func finish(
        _ boundary: DraftEditorLifecycleLocalBoundaryResult,
        plan: DraftEditorClosePlan,
        identity: DraftEditorLifecycleIdentity,
        session: DraftAutosaveSession,
        operations: DraftEditorLifecycleOperations
    ) async -> DraftEditorLifecycleLocalBoundaryResult {
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        guard plan.deleteDurableDraft else { return boundary }
        let retired = await operations.retire(session, .delete)
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        guard retired else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        return .retired(identity: identity)
    }

    private static func recoveryResult(
        for identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot?
    ) -> DraftEditorLifecycleLocalBoundaryResult {
        if let snapshot {
            return .recovery(identity: identity, snapshot: snapshot)
        }
        return .blocked(identity: identity)
    }
}
