// SPDX-License-Identifier: MIT

import Foundation
import GoogleAPIClientForREST_Gmail

protocol NativeGmailAccountService: NativeGmailSyncService, Sendable {
    func fetchProfile() async throws -> GTLRGmail_Profile
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse
    func fetchLabel(id: String) async throws -> GTLRGmail_Label
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label
    func updateLabelColor(
        id: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label
    func deleteLabel(id: String) async throws
    func fetchVacationSettings() async throws -> VacationSettings
    func updateVacationSettings(_ settings: VacationSettings) async throws
    func fetchSendAsIdentities() async throws -> [SendAsIdentity]
    func updateSignature(email: String, signatureHTML: String) async throws -> SendAsIdentity
    func fetchRawMessage(id: String) async throws -> GmailRawMessage
}

extension GmailService: NativeGmailAccountService {}

extension NativeGmailAccountService {
    func fetchLabel(id: String) async throws -> GTLRGmail_Label { throw AttachmentUnavailable() }
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label { throw AttachmentUnavailable() }
    func updateLabelColor(
        id: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label { throw AttachmentUnavailable() }
    func deleteLabel(id: String) async throws { throw AttachmentUnavailable() }
    func fetchVacationSettings() async throws -> VacationSettings { throw AttachmentUnavailable() }
    func updateVacationSettings(_ settings: VacationSettings) async throws { throw AttachmentUnavailable() }
    func fetchSendAsIdentities() async throws -> [SendAsIdentity] { throw AttachmentUnavailable() }
    func updateSignature(email: String, signatureHTML: String) async throws -> SendAsIdentity { throw AttachmentUnavailable() }
    func fetchRawMessage(id: String) async throws -> GmailRawMessage { throw AttachmentUnavailable() }
}

protocol NativeGmailDraftService: NativeGmailSendService {
    func listRawDraftPage(pageToken: String?) async throws -> GmailRawDraftPage
    func listRawDraftPage(rfcMessageID: String, pageToken: String?) async throws -> GmailRawDraftPage
    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope
    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope
    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope
    func deleteDraft(id: String) async throws
    func draftVersion(id: String) async throws -> String?
}

extension NativeGmailDraftService {
    func draftVersion(id: String) async throws -> String? { try await fetchRawDraft(id: id).message?.id }

    // Gmail's draft ID is stable across edits. Only the underlying message
    // ID identifies the copy this Mac last saw.
    func ownsDraft(_ id: String, accountID: String, store: MailPersistenceController) async throws -> Bool {
        guard let version = try store.metaValue(accountID: accountID, key: "draft_version:" + id),
              !version.isEmpty else { return false }
        do { return try await draftVersion(id: id) == version }
        catch GmailServiceError.requestFailed(let failure) where failure.statusCode == 404 { return false }
    }

    func replaceDraft(_ id: String, raw: String, threadID: String?, accountID: String,
                      store: MailPersistenceController) async throws -> GmailDraftEnvelope {
        guard try await ownsDraft(id, accountID: accountID, store: store) else {
            throw SwiftMailExplicitOperationError.reconciliationRequired
        }
        let saved = try await updateDraft(id: id, raw: raw, threadID: threadID)
        guard saved.id == id else { throw DraftCreateDispatchError.invalidResponse }
        try saved.rememberVersion(accountID, store)
        return saved
    }

    func listRawDraftPage(pageToken: String?) async throws -> GmailRawDraftPage {
        throw AttachmentUnavailable()
    }
    func listRawDraftPage(rfcMessageID: String, pageToken: String?) async throws -> GmailRawDraftPage {
        throw AttachmentUnavailable()
    }
    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope { throw AttachmentUnavailable() }
    func deleteDraft(id: String) async throws { throw AttachmentUnavailable() }
}

extension GmailService: NativeGmailDraftService {}

extension GmailDraftEnvelope {
    func rememberVersion(_ accountID: String, _ store: MailPersistenceController) throws {
        guard let version = message?.id, !version.isEmpty else { throw DraftCreateDispatchError.invalidResponse }
        try store.setMetaValue(accountID: accountID, key: "draft_version:" + id, value: version)
    }
}

protocol NativeMailboxActionQueue: Sendable {
    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail?

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt

    /// Drains any actions already queued (e.g. left over from a previous
    /// run) for `account`. Called every heartbeat tick, before sync.
    func drainReadyActions(account: Account) async
}

extension NativeMailboxActionQueue {
    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        throw SwiftMailExplicitOperationError.unsupported
    }

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail? {
        throw SwiftMailExplicitOperationError.unsupported
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        throw SwiftMailExplicitOperationError.unsupported
    }

    /// Default no-op so test doubles that only exercise `enqueueAndRun`
    /// don't also need to implement draining. `NativeActionQueue` provides
    /// the real implementation used in production.
    func drainReadyActions(account: Account) async {}
}

extension NativeActionQueue: NativeMailboxActionQueue {}

struct UnavailableNativeGmailAccountService: NativeGmailAccountService {
    let error: NativeSwiftMailEngineError

    func fetchProfile() async throws -> GTLRGmail_Profile {
        throw error
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        throw error
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        throw error
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw error
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        throw error
    }
}

struct UnavailableNativeGmailActionService: NativeGmailActionService {
    let error: NativeSwiftMailEngineError

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        throw error
    }
}
