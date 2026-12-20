// SPDX-License-Identifier: MIT

import Foundation

/// Decodes and executes the bounded mail-operation protocol used by the native UI and tests.
///
/// This actor is the deterministic policy layer between serialized operation inputs and the native
/// engine. It validates schema/version/limits, applies account and operation scope, and translates
/// engine results into stable envelopes. It does not decide approvals; callers register them in the
/// injected approval store before execution.
actor MailOperationExecutor {
    enum CreateCoordination {
        case succeeded(
            gmailDraftID: String,
            threadID: String?,
            sentSnapshot: DraftSaveRequest
        )
        case uncertain
    }
    static let inputByteLimit = 6 * 1_024 * 1_024
    static let identifierByteLimit = 1_024
    static let scopeItemLimit = 1_000
    static let recipientItemLimit = 100
    static let searchQueryByteLimit = 4_096
    static let mailboxByteLimit = 128
    static let subjectByteLimit = 32_768
    static let bodyHTMLByteLimit = 5 * 1_024 * 1_024
    static let maximumSnoozeSeconds: Int64 = 366 * 86_400

    static let implementedOperationIDs: Set<String> = [
        "searchMail",
        "getThread",
        "getThreadMessages",
        "archiveThread",
        "markRead",
        "markUnread",
        "snoozeThread",
        "setFollowUpReminder",
        "trashThread",
        "untrashThread",
        "markSpam",
        "unmarkSpam",
        "starThread",
        "unstarThread",
        "applyLabel",
        "removeLabel",
        "createDraft",
        "updateDraft",
        "deleteDraft",
        "sendMail",
        "respondToInvite",
        "undoSend",
    ]

    static let privilegedKeys = [
        "accountID",
        "requestID",
        "actor",
        "grantedScope",
        "scope",
        "risk",
        "approval",
        "approvalToken",
    ]

    let catalog: MailOperationCatalog
    let engine: any SwiftMailEngine
    let persistence: MailPersistenceController
    let approvalStore: any MailOperationApprovalStore
    let auditHasher: any MailOperationAuditHashing
    let wallClock: any MailOperationWallClock
    let monotonicClock: any MailOperationMonotonicClock
    private let accountLifecycle: AccountLifecycleBarrier

    nonisolated static func requiresApproval(
        risk: MailOperationRisk,
        actor: MailOperationActor
    ) -> Bool {
        switch risk {
        case .send, .destructive, .securityRestricted:
            return true
        case .mailboxMutation, .read, .draftWrite:
            return false
        }
    }

    init(
        catalog: MailOperationCatalog = .builtIn,
        engine: any SwiftMailEngine,
        persistence: MailPersistenceController,
        approvalStore: any MailOperationApprovalStore,
        auditHasher: any MailOperationAuditHashing,
        wallClock: any MailOperationWallClock = SystemMailOperationWallClock(),
        monotonicClock: any MailOperationMonotonicClock = ContinuousMailOperationClock(),
        accountLifecycle: AccountLifecycleBarrier = AccountLifecycleBarrier()
    ) {
        self.catalog = catalog
        self.engine = engine
        self.persistence = persistence
        self.approvalStore = approvalStore
        self.auditHasher = auditHasher
        self.wallClock = wallClock
        self.monotonicClock = monotonicClock
        self.accountLifecycle = accountLifecycle
    }

    func execute(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        let lease: AccountLifecycleBarrier.Lease
        do {
            lease = try await accountLifecycle.acquire(accountID: context.accountID)
        } catch {
            return failureEnvelope(
                id: id, context: context, code: .accountNotFound,
                reason: nil, field: "accountID"
            )
        }
        let result = await executeWithLease(id: id, input: input, context: context)
        await accountLifecycle.release(lease)
        return result
    }
}
