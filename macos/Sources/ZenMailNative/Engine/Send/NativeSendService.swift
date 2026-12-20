// SPDX-License-Identifier: MIT

// Coordinates MIME construction, Gmail send/draft operations, optimistic Sent insertion,
// event emission, and best-effort thread reconciliation. Compose UI remains in stores and
// views; transport and account authentication remain in account-specific Gmail services.

import Foundation

protocol NativeGmailSendService: NativeGmailAccountService {
    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage
}

extension GmailService: NativeGmailSendService {}

struct EmailAddress: Hashable, Codable, Sendable {
    let value: String

    init?(_ rawValue: String) {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !parts[1].isEmpty,
              !value.contains(where: \.isWhitespace) else {
            return nil
        }
        self.value = value
    }
}

struct AuthenticatedSender: Equatable, Sendable {
    let address: EmailAddress
    let displayName: String?
    let signatureHTML: String
}

struct AuthenticatedOutgoingEmail: Sendable {
    let transport: OutgoingEmail
    let sender: AuthenticatedSender

    init(_ transport: OutgoingEmail, sender: AuthenticatedSender) {
        var transport = transport
        // The serialized/UI identity has already been resolved. Keeping it
        // out of the MIME input prevents a later header change from
        // accidentally preferring stale transport metadata.
        transport.fromIdentity = nil
        self.transport = transport
        self.sender = sender
    }
}

enum NativeSendServiceError: Error, Equatable, LocalizedError {
    /// A compose window can outlive a settings refresh that removes an alias.
    /// Never send with a stale address: the next send must use a currently
    /// authorized Gmail identity selected by the user.
    case unavailableFromIdentity

    var errorDescription: String? {
        switch self {
        case .unavailableFromIdentity:
            "The selected From address is no longer available. Choose another address and try again."
        }
    }
}

struct NativeSendService {
    static let reconciliationMetaKeyPrefix = MailPersistenceController.sentReconciliationMetaKeyPrefix
    static let draftReservationMetaKeyPrefix = MailPersistenceController.sentDraftReservationMetaKeyPrefix
    private static let reconciliationMatchLimit = 2_000

    struct ReconciliationMarker: Codable {
        var actionID: String?
        let draftID: String?
        var gmailMessageID: String?
        let rfcMessageID: String?
        var status: String
        var threadID: String?
        var sentProjectionComplete: String?
        var draftCleanupComplete: String?
    }

    private let persistence: MailPersistenceController
    private let gmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService
    private let onEvent: @Sendable (EngineEvent) -> Void
    private let attachmentStagingStore: OutgoingAttachmentStagingStore
    private let localSentInsert: @Sendable (
        String,
        SentMessageResult,
        [MessageRecipient],
        [String]
    ) throws -> Void
    private let reconciliationMarkerWrite: @Sendable (String, String, String) throws -> Void
    private let reserveDispatch: @Sendable (String, String?, String, String) throws -> Void
    private let clearDispatch: @Sendable (String, String?, String) throws -> Void
    private let tombstoneSentDraft: @Sendable (String, String) throws -> Void
    private let mapper = MailSyncMapper()

    init(
        persistence: MailPersistenceController,
        gmailServiceFactory: @escaping @Sendable (Account) -> any NativeGmailAccountService,
        attachmentStagingStore: OutgoingAttachmentStagingStore = OutgoingAttachmentStagingStore(),
        localSentInsert: (@Sendable (
            String,
            SentMessageResult,
            [MessageRecipient],
            [String]
        ) throws -> Void)? = nil,
        reconciliationMarkerWrite: (@Sendable (String, String, String) throws -> Void)? = nil,
        reserveDispatch: (@Sendable (String, String?, String, String) throws -> Void)? = nil,
        clearDispatch: (@Sendable (String, String?, String) throws -> Void)? = nil,
        tombstoneSentDraft: (@Sendable (String, String) throws -> Void)? = nil,
        onEvent: @escaping @Sendable (EngineEvent) -> Void = { _ in }
    ) {
        self.persistence = persistence
        self.gmailServiceFactory = gmailServiceFactory
        self.attachmentStagingStore = attachmentStagingStore
        self.localSentInsert = localSentInsert ?? { accountID, result, recipients, references in
            try persistence.insertLocalSentMessage(
                accountID: accountID,
                result: result,
                recipients: recipients,
                references: references
            )
        }
        self.reconciliationMarkerWrite = reconciliationMarkerWrite ?? { accountID, key, value in
            try persistence.checkpointSend(accountID: accountID, key: key, value: value)
        }
        self.reserveDispatch = reserveDispatch ?? { accountID, draftID, key, value in
            try persistence.reserveSendDispatch(
                accountID: accountID,
                draftID: draftID,
                intentKey: key,
                intentValue: value
            )
        }
        self.clearDispatch = clearDispatch ?? { accountID, draftID, key in
            try persistence.clearSendDispatch(
                accountID: accountID,
                draftID: draftID,
                intentKey: key
            )
        }
        self.tombstoneSentDraft = tombstoneSentDraft ?? { accountID, draftID in
            try persistence.tombstoneDraft(accountID: accountID, draftID: draftID)
        }
        self.onEvent = onEvent
    }

    func send(
        _ email: OutgoingEmail,
        account: Account,
        actionID: String? = nil,
        allowImmediateDraftCleanup: Bool = true
    ) async throws -> SentMessageResult {
        let sender = try resolvedSender(for: email, account: account)
        var normalizedEmail = email
        normalizedEmail.fromIdentity = SendAsIdentity(
            email: sender.address.value,
            displayName: sender.displayName,
            signatureHTML: sender.signatureHTML,
            isPrimary: sender.address.value == EmailAddress(account.email)?.value
        )
        let senderEmail = sender.address.value
        let service = try sendService(for: account)
        let matchingDraft = try persistence.matchingDraftForSend(accountID: account.id, email: normalizedEmail)
        let tracksDraftCleanup = matchingDraft != nil && draftIDForCleanup(email: normalizedEmail) != nil
        let built = try MailMIMEBuilder.build(
            AuthenticatedOutgoingEmail(normalizedEmail, sender: sender),
            existingReferences: try existingReferences(for: normalizedEmail, accountID: account.id),
            now: Date(),
            idSeed: UUID(),
            rfcMessageID: matchingDraft.map {
                DraftLifecycleMessageID.make(
                    accountID: account.id,
                    draftID: $0.draftID,
                    createdAt: $0.createdAt
                )
            },
            attachmentFileURL: { attachment in
                guard let draftID = normalizedEmail.draftID else { throw OutgoingAttachmentError.unavailable }
                return try attachmentStagingStore.fileURL(
                    for: attachment,
                    accountID: account.id,
                    draftID: draftID
                )
            }
        )
        let draftID = normalizedEmail.draftID
        let markerKey = Self.reconciliationMetaKeyPrefix + built.rfcMessageID
        var intent = ReconciliationMarker(
            actionID: actionID,
            draftID: draftID,
            gmailMessageID: nil,
            rfcMessageID: built.rfcMessageID,
            status: "dispatching",
            threadID: nil
        )
        let dispatchingMarkerValue = try reconciliationMarkerValue(intent)
        // This is the last durable boundary before any Gmail write request.
        // If it fails, no request is dispatched and the draft bytes remain.
        try reserveDispatch(account.id, draftID, markerKey, dispatchingMarkerValue)

        let sent: GmailSentMessage
        do {
            // One immutable MIME payload, even if the remote draft changes during Undo.
            sent = try await service.sendRawMessage(built.rawBase64URL, threadID: normalizedEmail.threadID)
        } catch {
            if isExplicitlySafeDispatchFailure(error) {
                do {
                    try clearDispatch(account.id, draftID, markerKey)
                } catch {
                    ZenLog.send.error("safe send failure could not clear dispatch intent: \(String(describing: type(of: error)), privacy: .public)")
                }
                throw error
            }
            // A transport interruption can follow a successful Gmail write.
            // The queue must leave this dispatch for Sent reconciliation.
            throw ZenMailExplicitOperationError.reconciliationRequired
        }
        // A decoded 2xx body is not sufficient proof of a confirmed send.
        // Gmail's Message resource must carry nonblank canonical identifiers;
        // otherwise dispatch occurred but its outcome is uncertain.
        let validatedSent = try validateSentResponse(sent)
        let resolvedThreadID = validatedSent.threadID
        let result = SentMessageResult(
            gmailMessageID: validatedSent.messageID,
            threadID: resolvedThreadID,
            date: built.date,
            senderEmail: senderEmail,
            bodyHTML: normalizedEmail.bodyHTML,
            subject: normalizedEmail.subject,
            rfcMessageID: built.rfcMessageID
        )

        do {
            intent.status = "confirmed"
            intent.gmailMessageID = validatedSent.messageID
            intent.threadID = resolvedThreadID
            try reconciliationMarkerWrite(account.id, markerKey, reconciliationMarkerValue(intent))
        } catch {
            // Gmail confirmed the send, but the original dispatching intent is
            // still the only durable truth. Recovery will search by RFC id.
            ZenLog.send.error("confirmed send marker update failed; dispatch intent retained: \(String(describing: type(of: error)), privacy: .public)")
            onEvent(EngineEvent(
                kind: .syncError,
                accountID: account.id,
                threadID: resolvedThreadID,
                newCount: nil
            ))
            return result
        }
        do {
            try localSentInsert(
                account.id,
                result,
                recipients(for: normalizedEmail),
                built.references
            )
        } catch {
            ZenLog.send.error("Gmail confirmed send but local sent projection failed: \(String(describing: type(of: error)), privacy: .public)")
            onEvent(EngineEvent(
                kind: .syncError,
                accountID: account.id,
                threadID: resolvedThreadID,
                newCount: nil
            ))
            return result
        }
        if tracksDraftCleanup {
            do {
                intent.sentProjectionComplete = "true"
                try reconciliationMarkerWrite(account.id, markerKey, reconciliationMarkerValue(intent))
            } catch {
                ZenLog.send.error("sent projection checkpoint failed; confirmed marker retained")
                return result
            }
        }
        do {
            var retainMarkerForDeferredCleanup = false
            if let draftID {
                try tombstoneSentDraft(account.id, draftID)
                if tracksDraftCleanup && !allowImmediateDraftCleanup {
                    retainMarkerForDeferredCleanup = true
                }
            }
            if tracksDraftCleanup, let draftID, !retainMarkerForDeferredCleanup {
                try await cleanRemoteDrafts(
                    draftID: draftID,
                    account: account,
                    service: service
                )
                intent.draftCleanupComplete = "true"
                try reconciliationMarkerWrite(account.id, markerKey, reconciliationMarkerValue(intent))
                try completeLocalDraftCleanup(draftID: draftID, accountID: account.id)
            } else if let draftID {
                if !retainMarkerForDeferredCleanup {
                    try attachmentStagingStore.removeDraft(accountID: account.id, draftID: draftID)
                }
            }
            if !retainMarkerForDeferredCleanup {
                try clearDispatch(account.id, draftID, markerKey)
            }
        } catch {
            ZenLog.send.error("confirmed send reconciliation retained for retry: \(String(describing: type(of: error)), privacy: .public)")
            onEvent(EngineEvent(
                kind: .syncError,
                accountID: account.id,
                threadID: resolvedThreadID,
                newCount: nil
            ))
            return result
        }
        onEvent(EngineEvent(
            kind: .emailUpdated,
            accountID: account.id,
            threadID: resolvedThreadID,
            newCount: nil
        ))
        do {
            try await refreshThread(id: resolvedThreadID, accountID: account.id, service: service)
        } catch {
            if !(error is CancellationError) {
                ZenLog.send.error("sent thread refresh failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            onEvent(EngineEvent(
                kind: .syncError,
                accountID: account.id,
                threadID: resolvedThreadID,
                newCount: nil
            ))
        }
        return result
    }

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
                ZenLog.send.error("invalid sent-message reconciliation marker retained")
                continue
            }

            guard marker.status == "confirmed" || marker.status == "dispatching" else {
                ZenLog.send.error("unknown sent-message reconciliation status retained")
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
                let snapshot: MailSyncThreadSnapshot?
                if marker.status == "confirmed" {
                    guard let gmailMessageID = marker.gmailMessageID,
                          let threadID = marker.threadID else {
                        ZenLog.send.error("incomplete confirmed-send marker retained")
                        continue
                    }
                    let fetchEpoch = try persistence.beginSyncRead()
                    do {
                        let raw = try await service.fetchContentThread(id: threadID)
                        let candidate = try mapper.snapshot(from: raw, accountID: account.id, fetchEpoch: fetchEpoch)
                        snapshot = candidate.messages.contains { $0.gmailMessageID == gmailMessageID } ? candidate : nil
                    } catch GmailServiceError.requestFailed(let failure) where failure.statusCode == 404 {
                        // Gmail already confirmed delivery. A deleted conversation
                        // has no Sent projection to recover.
                        snapshot = nil
                        projectionComplete = true
                        try checkpoint()
                    }
                } else {
                    guard let rfcMessageID = marker.rfcMessageID else {
                        ZenLog.send.error("incomplete dispatching-send marker retained")
                        continue
                    }
                    snapshot = try await exactSentSnapshot(
                        rfcMessageID: rfcMessageID,
                        accountID: account.id,
                        service: service
                    )
                }
                if let snapshot {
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
                try await cleanRemoteDrafts(
                    draftID: draftID,
                    account: account,
                    service: service
                )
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
                        kind: .emailUpdated,
                        accountID: account.id,
                        threadID: resolvedThreadID,
                        newCount: nil
                    ))
                }
            }
        }
    }

    private func cleanRemoteDrafts(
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
                _ = try await NativeZenMailEngine.cleanTerminalDraftsRemotely(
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

    private func completeLocalDraftCleanup(draftID: String, accountID: String) throws {
        try persistence.completeDraftTerminalRecovery(
            accountID: accountID,
            draftID: draftID,
            deleteDisposition: .remoteAlreadyAbsent
        )
        try? attachmentStagingStore.removeDraft(accountID: accountID, draftID: draftID)
    }

    private func draftIDForCleanup(email: OutgoingEmail) -> String? {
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
                throw ZenMailExplicitOperationError.reconciliationRequired
            }
            for summary in page.threads {
                guard !summary.id.isEmpty else {
                    throw ZenMailExplicitOperationError.reconciliationRequired
                }
                candidateThreadIDs.insert(summary.id)
            }
            if let nextPageToken = page.nextPageToken {
                guard !nextPageToken.isEmpty,
                      seenPageTokens.insert(nextPageToken).inserted else {
                    throw ZenMailExplicitOperationError.reconciliationRequired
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

    /// Resolves view/operation transport data into the only sender type the
    /// MIME builder accepts. The account address is authenticated by OAuth;
    /// aliases are authenticated only by the account-scoped Send-As cache.
    private func resolvedSender(
        for email: OutgoingEmail,
        account: Account
    ) throws -> AuthenticatedSender {
        guard let accountAddress = EmailAddress(account.email) else {
            throw NativeSendServiceError.unavailableFromIdentity
        }
        let requestedAddress: EmailAddress
        if let requestedIdentity = email.fromIdentity {
            guard let parsed = EmailAddress(requestedIdentity.email) else {
                throw NativeSendServiceError.unavailableFromIdentity
            }
            requestedAddress = parsed
        } else {
            requestedAddress = accountAddress
        }
        let identities = try persistence.identities(accountID: account.id)
        if requestedAddress == accountAddress {
            if let canonical = identities.first(where: {
                EmailAddress($0.email) == accountAddress
            }) {
                let canonicalDisplayName = canonical.displayName?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return AuthenticatedSender(
                    address: accountAddress,
                    displayName: canonicalDisplayName?.isEmpty == false
                        ? canonicalDisplayName
                        : account.displayName,
                    signatureHTML: canonical.signatureHTML
                )
            }
            return try Self.authenticatedAccountSender(for: account)
        }
        guard let canonical = identities.first(where: {
            EmailAddress($0.email) == requestedAddress
        }) else {
            throw NativeSendServiceError.unavailableFromIdentity
        }
        return AuthenticatedSender(
            address: requestedAddress,
            displayName: canonical.displayName,
            signatureHTML: canonical.signatureHTML
        )
    }

    static func authenticatedAccountSender(for account: Account) throws -> AuthenticatedSender {
        guard let address = EmailAddress(account.email) else {
            throw NativeSendServiceError.unavailableFromIdentity
        }
        return AuthenticatedSender(
            address: address,
            displayName: account.displayName,
            signatureHTML: ""
        )
    }

    private func sendService(for account: Account) throws -> any NativeGmailSendService {
        let service = gmailServiceFactory(account)
        guard let sendService = service as? any NativeGmailSendService else {
            throw NativeZenMailEngineError.customGmailServiceFactoryRequiresExplicitSendService
        }
        return sendService
    }

    private func existingReferences(for email: OutgoingEmail, accountID: String) throws -> [String] {
        guard let threadID = email.threadID else {
            return []
        }
        let messages = try persistence.messageProjection(accountID: accountID, threadID: threadID)
        return Self.referenceAncestors(
            for: email.replyToRFCMessageID,
            in: messages
        )
    }

    /// RFC reply ancestry must follow the message the user selected, not the
    /// newest message in the Gmail conversation. The MIME builder appends the
    /// selected parent's Message-ID after these ancestors.
    static func referenceAncestors(
        for replyToRFCMessageID: String?,
        in messages: [MailMessage]
    ) -> [String] {
        guard let replyToRFCMessageID else {
            return messages.last?.references ?? []
        }
        guard let parent = messages.first(where: {
            $0.rfcMessageID == replyToRFCMessageID
                || $0.id == replyToRFCMessageID
                || $0.gmailMessageID == replyToRFCMessageID
        }) else {
            return []
        }
        if !parent.references.isEmpty {
            return parent.references
        }
        return parent.inReplyTo.map { [$0] } ?? []
    }

    private func recipients(for email: OutgoingEmail) -> [MessageRecipient] {
        email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
            + email.cc.map { MessageRecipient(name: nil, email: $0, kind: "cc") }
            + email.bcc.map { MessageRecipient(name: nil, email: $0, kind: "bcc") }
    }

    private func isExplicitlySafeDispatchFailure(_ error: any Error) -> Bool {
        if let engineError = error as? NativeZenMailEngineError,
           engineError == .customGmailServiceFactoryRequiresExplicitDraftService {
            // This capability guard runs after the durable reservation but
            // before updateDraft/sendDraft or any fallback send can start.
            return true
        }
        guard let gmailError = error as? GmailServiceError else { return false }
        switch gmailError {
        case .missingAccount, .missingTokens, .tokenLookupFailed,
             .invalidMaxResults, .invalidBatchModifyMessageCount,
             .invalidRequest, .reauthRequired:
            // These failures are generated before a valid Gmail write can be
            // accepted, so retrying does not risk duplicating a message.
            return true
        case .requestFailed(let failure):
            // An explicit 4xx response rejected the write. Server responses,
            // transports, malformed payloads, cancellation, decoding errors,
            // and unknown/custom errors all remain uncertain by default.
            return (400...499).contains(failure.statusCode)
        case .transportFailed, .invalidPayload:
            return false
        }
    }

    private func validateSentResponse(
        _ sent: GmailSentMessage
    ) throws -> (messageID: String, threadID: String) {
        let messageID = sent.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !messageID.isEmpty, messageID == sent.id else {
            throw GmailServiceError.invalidPayload("send response has invalid message id")
        }
        guard let rawThreadID = sent.threadId else {
            throw GmailServiceError.invalidPayload("send response is missing thread id")
        }
        let threadID = rawThreadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !threadID.isEmpty, threadID == rawThreadID else {
            throw GmailServiceError.invalidPayload("send response has invalid thread id")
        }
        return (messageID, threadID)
    }

    private func reconciliationMarkerValue(_ marker: ReconciliationMarker) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(marker), as: UTF8.self)
    }

    private func refreshThread(
        id: String,
        accountID: String,
        service: any NativeGmailSendService
    ) async throws {
        let fetchEpoch = try persistence.beginSyncRead()
        let rawThread = try await service.fetchContentThread(id: id)
        let snapshot = try mapper.snapshot(from: rawThread, accountID: accountID, fetchEpoch: fetchEpoch)
        try persistence.upsertSyncedThread(snapshot)
    }
}
