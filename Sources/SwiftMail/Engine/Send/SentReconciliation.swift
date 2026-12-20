// SPDX-License-Identifier: MIT

import Foundation

extension NativeSendService {
    func reconcilePendingSentMessages(account: Account) async throws {
        let service = gmailServiceFactory(account)
        for obligation in try persistence.metaValues(
            accountID: account.id,
            keyPrefix: Self.reconciliationMetaKeyPrefix
        ) {
            guard var marker = try? JSONDecoder().decode(
                ReconciliationMarker.self,
                from: Data(obligation.value.utf8)
            )
            else {
                AppLog.send.error("invalid sent-message reconciliation marker retained")
                continue
            }

            guard marker.status == "confirmed" || marker.status == "dispatching" else {
                AppLog.send.error("unknown sent-message reconciliation status retained")
                continue
            }
            var projectionComplete = marker.sentProjectionComplete == "true"
            var cleanupComplete = marker.draftCleanupComplete == "true" || marker.draftID == nil
            func checkpoint() throws {
                marker.sentProjectionComplete = String(projectionComplete)
                marker.draftCleanupComplete = String(cleanupComplete)
                try reconciliationMarkerWrite(account.id, obligation.key, reconciliationMarkerValue(marker))
            }

            if !projectionComplete {
                let outcome = try await sentProjection(marker, account: account, service: service)
                switch outcome {
                case .incomplete: continue
                case .confirmedMissing:
                    projectionComplete = true
                    try checkpoint()
                case .awaitingSync: break
                case .matched(let snapshot):
                    guard try persistence.metaValue(accountID: account.id, key: obligation.key) == obligation.value else { continue }
                    try persistence.upsertSyncedThread(snapshot)
                    projectionComplete = true
                    marker.threadID = snapshot.threadID
                    try checkpoint()
                }
            }

            // A transport interruption leaves a dispatch reservation, not proof of
            // delivery. A missing Sent match may also mean indexing is delayed.
            guard marker.status == "confirmed" || projectionComplete else { continue }
            if !cleanupComplete, let draftID = marker.draftID {
                try tombstoneSentDraft(account.id, draftID)
                try await cleanRemoteDrafts(draftID: draftID, account: account, service: service)
                cleanupComplete = true
                try checkpoint()
            }

            if projectionComplete && cleanupComplete {
                if let draftID = marker.draftID {
                    try completeLocalDraftCleanup(draftID: draftID, accountID: account.id)
                }
                try clearDispatch(account.id, marker.draftID, obligation.key)
                if let resolvedThreadID = marker.threadID {
                    onEvent(EngineEvent(
                        kind: .emailUpdated, accountID: account.id, threadID: resolvedThreadID,
                        newCount: nil
                    ))
                }
            }
        }
    }

    func cleanRemoteDrafts(
        draftID: String,
        account: Account,
        service: any NativeGmailAccountService
    ) async throws {
        if let draftService = service as? any NativeGmailDraftService,
           let draft = try persistence.draftForRecovery(
               accountID: account.id,
               draftID: draftID
           ) {
            do {
                _ = try await NativeSwiftMailEngine.cleanTerminalDraftsRemotely(
                    draft,
                    account: account,
                    service: draftService,
                    persistence: persistence
                )
                return
            } catch is AttachmentUnavailable {
                // Compatibility for partial test doubles. Production Gmail
                // services implement the complete lookup and delete surface.
            }
        }
    }

    func completeLocalDraftCleanup(draftID: String, accountID: String) throws {
        try persistence.completeDraftTerminalRecovery(
            accountID: accountID,
            draftID: draftID,
            deleteDisposition: .remoteAlreadyAbsent
        )
        try? attachmentStagingStore.removeDraft(accountID: accountID, draftID: draftID)
    }

    func draftIDForCleanup(email: OutgoingEmail) -> String? {
        email.draftID?.isEmpty == false ? email.draftID : nil
    }

    private func exactSentSnapshot(
        rfcMessageID: String,
        accountID: String,
        service: any NativeGmailAccountService
    ) async throws -> MailSyncThreadSnapshot? {
        var candidateThreadIDs: Set<String> = []
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        repeat {
            let page = try await service.listRawThreadPage(
                labelIDs: [],
                maxResults: nil,
                pageToken: pageToken,
                query: "rfc822msgid:\(rfcMessageID)",
                includeSpamTrash: true
            )
            guard candidateThreadIDs.count + page.threads.count
                    < Self.reconciliationMatchLimit else {
                throw SwiftMailExplicitOperationError.reconciliationRequired
            }
            for summary in page.threads {
                guard !summary.id.isEmpty else {
                    throw SwiftMailExplicitOperationError.reconciliationRequired
                }
                candidateThreadIDs.insert(summary.id)
            }
            if let nextPageToken = page.nextPageToken {
                guard !nextPageToken.isEmpty,
                      seenPageTokens.insert(nextPageToken).inserted else {
                    throw SwiftMailExplicitOperationError.reconciliationRequired
                }
                pageToken = nextPageToken
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        var exact: [MailSyncThreadSnapshot] = []
        for threadID in candidateThreadIDs.sorted() {
            let fetchEpoch = try persistence.beginSyncRead()
            let rawThread = try await service.fetchContentThread(id: threadID)
            let candidate = try mapper.snapshot(from: rawThread, accountID: accountID, fetchEpoch: fetchEpoch)
            if candidate.messages.contains(where: {
                $0.rfcMessageID == rfcMessageID && $0.labels.contains("SENT")
            }) {
                exact.append(candidate)
            }
        }
        return exact.sorted { $0.threadID < $1.threadID }.first
    }

    private enum Projection {
        case incomplete
        case confirmedMissing
        case awaitingSync
        case matched(MailSyncThreadSnapshot)
    }

    private func sentProjection(_ marker: ReconciliationMarker, account: Account,
                                service: any NativeGmailAccountService) async throws -> Projection {
        let snapshot: MailSyncThreadSnapshot?
        if marker.status == "confirmed" {
            guard let gmailMessageID = marker.gmailMessageID,
                  let threadID = marker.threadID else {
                AppLog.send.error("incomplete confirmed-send marker retained")
                return .incomplete
            }
            let fetchEpoch = try persistence.beginSyncRead()
            do {
                let raw = try await service.fetchContentThread(id: threadID)
                let candidate = try mapper.snapshot(from: raw, accountID: account.id, fetchEpoch: fetchEpoch)
                snapshot = candidate.messages.contains { $0.gmailMessageID == gmailMessageID } ? candidate : nil
            } catch GmailServiceError.requestFailed(let failure) where failure.statusCode == 404 {
                // Gmail already confirmed delivery. A deleted conversation
                // has no Sent projection to recover.
                return .confirmedMissing
            }
        } else {
            guard let rfcMessageID = marker.rfcMessageID else {
                AppLog.send.error("incomplete dispatching-send marker retained")
                return .incomplete
            }
            snapshot = try await exactSentSnapshot(
                rfcMessageID: rfcMessageID,
                accountID: account.id,
                service: service
            )
        }
        return snapshot.map(Projection.matched) ?? .awaitingSync
    }
}
