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
    static let reconciliationMatchLimit = 2_000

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

    let persistence: MailPersistenceController
    let gmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService
    let onEvent: @Sendable (EngineEvent) -> Void
    let attachmentStagingStore: OutgoingAttachmentStagingStore
    private let localSentInsert: @Sendable (
        String,
        SentMessageResult,
        [MessageRecipient],
        [String]
    ) throws -> Void
    let reconciliationMarkerWrite: @Sendable (String, String, String) throws -> Void
    private let reserveDispatch: @Sendable (String, String?, String, String) throws -> Void
    let clearDispatch: @Sendable (String, String?, String) throws -> Void
    let tombstoneSentDraft: @Sendable (String, String) throws -> Void
    let mapper = MailSyncMapper()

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
            email: sender.address.value, displayName: sender.displayName,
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
        let intent = ReconciliationMarker(
            actionID: actionID, draftID: draftID, gmailMessageID: nil, rfcMessageID: built.rfcMessageID,
            status: "dispatching", threadID: nil
        )
        let dispatchingMarkerValue = try reconciliationMarkerValue(intent)
        // This is the last durable boundary before any Gmail write request.
        // If it fails, no request is dispatched and the draft bytes remain.
        try reserveDispatch(account.id, draftID, markerKey, dispatchingMarkerValue)

        let sent = try await dispatch(built, via: service, account: account, email: normalizedEmail, key: markerKey)
        // A decoded 2xx body is not sufficient proof of a confirmed send.
        // Gmail's Message resource must carry nonblank canonical identifiers;
        // otherwise dispatch occurred but its outcome is uncertain.
        let validatedSent = try validateSentResponse(sent)
        let resolvedThreadID = validatedSent.threadID
        let result = SentMessageResult(
            gmailMessageID: validatedSent.messageID, threadID: resolvedThreadID, date: built.date,
            senderEmail: senderEmail, bodyHTML: normalizedEmail.bodyHTML,
            subject: normalizedEmail.subject, rfcMessageID: built.rfcMessageID
        )
        await recordSent(result, account: account, email: normalizedEmail, built: built, service: service,
                         intent: intent, markerKey: markerKey, tracksDraftCleanup: tracksDraftCleanup,
                         allowImmediateDraftCleanup: allowImmediateDraftCleanup)
        return result
    }

    private func dispatch(_ built: BuiltOutgoingMessage, via service: any NativeGmailSendService,
                          account: Account, email: OutgoingEmail, key: String) async throws -> GmailSentMessage {
        do {
            // One immutable MIME payload, even if the remote draft changes during Undo.
            return try await service.sendRawMessage(built.rawBase64URL, threadID: email.threadID)
        } catch {
            if isExplicitlySafeDispatchFailure(error) {
                do {
                    try clearDispatch(account.id, email.draftID, key)
                } catch {
                    AppLog.send.error("safe send failure could not clear dispatch intent: \(String(describing: type(of: error)), privacy: .public)")
                }
                throw error
            }
            // A transport interruption can follow a successful Gmail write.
            // The queue must leave this dispatch for Sent reconciliation.
            throw SwiftMailExplicitOperationError.reconciliationRequired
        }
    }

    /// Delivery is confirmed. Leave the recovery marker in place on any local failure.
    private func recordSent(_ result: SentMessageResult, account: Account, email: OutgoingEmail,
                            built: BuiltOutgoingMessage, service: any NativeGmailSendService,
                            intent: ReconciliationMarker, markerKey: String, tracksDraftCleanup: Bool,
                            allowImmediateDraftCleanup: Bool) async {
        var intent = intent
        let resolvedThreadID = result.threadID
        do {
            intent.status = "confirmed"
            intent.gmailMessageID = result.gmailMessageID
            intent.threadID = resolvedThreadID
            try reconciliationMarkerWrite(account.id, markerKey, reconciliationMarkerValue(intent))
        } catch {
            // Gmail confirmed the send, but the original dispatching intent is
            // still the only durable truth. Recovery will search by RFC id.
            AppLog.send.error("confirmed send marker update failed; dispatch intent retained: \(String(describing: type(of: error)), privacy: .public)")
            onEvent(EngineEvent(
                kind: .syncError, accountID: account.id, threadID: resolvedThreadID, newCount: nil
            ))
            return
        }
        do {
            try localSentInsert(account.id, result, recipients(for: email), built.references)
        } catch {
            AppLog.send.error("Gmail confirmed send but local sent projection failed: \(String(describing: type(of: error)), privacy: .public)")
            onEvent(EngineEvent(
                kind: .syncError, accountID: account.id, threadID: resolvedThreadID, newCount: nil
            ))
            return
        }
        if tracksDraftCleanup {
            do {
                intent.sentProjectionComplete = "true"
                try reconciliationMarkerWrite(account.id, markerKey, reconciliationMarkerValue(intent))
            } catch {
                AppLog.send.error("sent projection checkpoint failed; confirmed marker retained")
                return
            }
        }
        await finishSentDraft(intent, account: account, service: service, markerKey: markerKey,
                              thread: resolvedThreadID, tracksDraftCleanup: tracksDraftCleanup,
                              allowImmediateDraftCleanup: allowImmediateDraftCleanup)
    }

    private func finishSentDraft(_ marker: ReconciliationMarker, account: Account, service: any NativeGmailSendService,
                                 markerKey: String, thread resolvedThreadID: String, tracksDraftCleanup: Bool,
                                 allowImmediateDraftCleanup: Bool) async {
        let draftID = marker.draftID
        var intent = marker
        do {
            var retainMarkerForDeferredCleanup = false
            if let draftID {
                try tombstoneSentDraft(account.id, draftID)
                if tracksDraftCleanup && !allowImmediateDraftCleanup {
                    retainMarkerForDeferredCleanup = true
                }
            }
            if tracksDraftCleanup, let draftID, !retainMarkerForDeferredCleanup {
                try await cleanRemoteDrafts(draftID: draftID, account: account, service: service)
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
            AppLog.send.error("confirmed send reconciliation retained for retry: \(String(describing: type(of: error)), privacy: .public)")
            onEvent(EngineEvent(
                kind: .syncError, accountID: account.id, threadID: resolvedThreadID, newCount: nil
            ))
            return
        }
        onEvent(EngineEvent(
            kind: .emailUpdated, accountID: account.id, threadID: resolvedThreadID,
            newCount: nil
        ))
        do {
            try await refreshThread(id: resolvedThreadID, accountID: account.id, service: service)
        } catch {
            if !(error is CancellationError) {
                AppLog.send.error("sent thread refresh failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            onEvent(EngineEvent(
                kind: .syncError, accountID: account.id, threadID: resolvedThreadID, newCount: nil
            ))
        }
    }
}
