// SPDX-License-Identifier: MIT

import Foundation

extension NativeSendService {
    /// Resolves view/operation transport data into the only sender type the
    /// MIME builder accepts. The account address is authenticated by OAuth;
    /// aliases are authenticated only by the account-scoped Send-As cache.
    func resolvedSender(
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

    func sendService(for account: Account) throws -> any NativeGmailSendService {
        let service = gmailServiceFactory(account)
        guard let sendService = service as? any NativeGmailSendService else {
            throw NativeSwiftMailEngineError.customGmailServiceFactoryRequiresExplicitSendService
        }
        return sendService
    }

    func existingReferences(for email: OutgoingEmail, accountID: String) throws -> [String] {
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

    func recipients(for email: OutgoingEmail) -> [MessageRecipient] {
        email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
            + email.cc.map { MessageRecipient(name: nil, email: $0, kind: "cc") }
            + email.bcc.map { MessageRecipient(name: nil, email: $0, kind: "bcc") }
    }

    func isExplicitlySafeDispatchFailure(_ error: any Error) -> Bool {
        if let engineError = error as? NativeSwiftMailEngineError,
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

    func validateSentResponse(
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

    func reconciliationMarkerValue(_ marker: ReconciliationMarker) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(marker), as: UTF8.self)
    }

    func refreshThread(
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
