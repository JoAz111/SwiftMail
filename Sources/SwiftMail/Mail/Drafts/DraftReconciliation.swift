// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    static func reconcileUncertainDraftCreate(
        _ draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        clock: @escaping @Sendable () -> Date
    ) async throws -> DraftCreateReconciliationResult {
        if let knownDraftID = draft.gmailDraftID, !knownDraftID.isEmpty {
            return .recovered(try await reconcilePostCreateCleanup(
                knownDraftID: knownDraftID,
                draft: draft,
                account: account,
                service: service,
                persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore,
                clock: clock
            ))
        }
        let messageID = DraftLifecycleMessageID.make(
            accountID: account.id,
            draftID: draft.draftID,
            createdAt: draft.createdAt
        )
        let exactMatches = try await exactDraftMatches(
            rfcMessageID: messageID,
            service: service
        )
        let lookupCompletedAt = clock()
        guard let retained = exactMatches.first else {
            switch try persistence.recordDraftCreateNoMatch(
                accountID: account.id,
                draftID: draft.draftID,
                now: lookupCompletedAt,
                graceInterval: draftCreateReconciliationGrace
            ) {
            case .waiting:
                throw DraftCreateReconciliationError.waitingForGrace
            case .createEligible:
                return .createEligible
            }
        }

        // The RFC ID survives edits. After losing a create response, adopt
        // a single identical copy without issuing a destructive PUT.
        guard exactMatches.count == 1, let raw = retained.message,
              let newest = try persistence.draft(accountID: account.id, draftID: draft.draftID),
              newest.attachments.isEmpty else {
            throw SwiftMailExplicitOperationError.reconciliationRequired
        }
        let parsed = try GmailMessageParser().parse(try await service.resolveBody(raw))
        guard parsed.bodyAvailable, parsed.attachments.isEmpty,
              parsed.to.map(\.email) == newest.to, parsed.cc.map(\.email) == newest.cc,
              parsed.bcc.map(\.email) == newest.bcc, parsed.subject == newest.subject,
              parsed.html == newest.bodyHTML, parsed.inReplyTo == newest.replyToRFCMessageID
        else { throw SwiftMailExplicitOperationError.reconciliationRequired }
        try retained.rememberVersion(account.id, persistence)
        let completed = try completedDraftRecord(persistence.completeDraftRemoteSave(
            accountID: account.id,
            sentSnapshot: draftSaveRequest(from: newest),
            gmailDraftID: retained.id,
            threadID: raw.threadId,
            now: clock()
        ))
        return .recovered(completed)
    }

    private static func reconcilePostCreateCleanup(
        knownDraftID: String,
        draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        clock: @escaping @Sendable () -> Date
    ) async throws -> DraftRecord {
        let messageID = DraftLifecycleMessageID.make(
            accountID: account.id,
            draftID: draft.draftID,
            createdAt: draft.createdAt
        )
        let exactMatches = try await exactDraftMatches(
            rfcMessageID: messageID,
            service: service
        )
        for duplicate in exactMatches where duplicate.id != knownDraftID {
            guard try await service.ownsDraft(duplicate.id, accountID: account.id, store: persistence) else { continue }
            try await service.deleteDraft(id: duplicate.id)
            try persistence.deleteMetaValue(accountID: account.id, key: "draft_version:" + duplicate.id)
        }
        guard let newest = try persistence.draft(
            accountID: account.id,
            draftID: draft.draftID
        ) else {
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
        let sentSnapshot = draftSaveRequest(from: newest)
        let built = try buildDraftMIME(
            newest,
            account: account,
            persistence: persistence,
            outgoingAttachmentStore: outgoingAttachmentStore,
        )
        let envelope = try await service.replaceDraft(
            knownDraftID, raw: built.rawBase64URL, threadID: newest.threadID,
            accountID: account.id, store: persistence
        )
        guard envelope.id == knownDraftID, !envelope.id.isEmpty else {
            throw DraftCreateDispatchError.invalidResponse
        }
        return try completedDraftRecord(persistence.completeDraftRemoteSave(
            accountID: account.id,
            sentSnapshot: sentSnapshot,
            gmailDraftID: knownDraftID,
            threadID: envelope.message?.threadId,
            now: clock()
        ))
    }

    static func exactDraftMatches(
        rfcMessageID: String,
        service: any NativeGmailDraftService
    ) async throws -> [GmailDraftEnvelope] {
        var candidateIDs: [String] = []
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        repeat {
            let page = try await service.listRawDraftPage(
                rfcMessageID: rfcMessageID,
                pageToken: pageToken
            )
            guard candidateIDs.count + page.drafts.count
                    < draftCreateReconciliationMatchLimit else {
                throw DraftCreateReconciliationError.incomplete
            }
            for candidate in page.drafts {
                guard !candidate.id.isEmpty else {
                    throw DraftCreateReconciliationError.incomplete
                }
                candidateIDs.append(candidate.id)
            }
            if let nextPageToken = page.nextPageToken {
                guard !nextPageToken.isEmpty,
                      seenPageTokens.insert(nextPageToken).inserted else {
                    throw DraftCreateReconciliationError.incomplete
                }
                pageToken = nextPageToken
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        var exact: [GmailDraftEnvelope] = []
        for candidateID in Set(candidateIDs).sorted() {
            let fetched = try await service.fetchRawDraft(id: candidateID)
            guard fetched.id == candidateID, !fetched.id.isEmpty else {
                throw DraftCreateReconciliationError.incomplete
            }
            let fetchedMessageID = fetched.message?.payload?.headers?.first(where: {
                $0.name.caseInsensitiveCompare("Message-ID") == .orderedSame
            })?.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if fetchedMessageID == rfcMessageID {
                exact.append(fetched)
            }
        }
        return exact.sorted { $0.id < $1.id }
    }
}
