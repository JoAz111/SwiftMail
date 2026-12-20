// SPDX-License-Identifier: MIT

import Foundation
import GoogleAPIClientForREST_Gmail

extension GmailService {
    func modifyMessage(
        id: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws -> GmailSentMessage {
        try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/messages/\(percentEncodedPathSegment(id))/modify",
            body: [
                "addLabelIds": addLabelIDs,
                "removeLabelIds": removeLabelIDs,
            ],
            as: GmailSentMessage.self
        )
    }

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        guard !ids.isEmpty, ids.count <= 1_000 else {
            throw GmailServiceError.invalidBatchModifyMessageCount(ids.count)
        }
        _ = try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/messages/batchModify",
            body: [
                "ids": ids,
                "addLabelIds": addLabelIDs,
                "removeLabelIds": removeLabelIDs,
            ],
            as: EmptyGmailResponse.self
        )
    }

    func trashThread(id: String) async throws {
        _ = try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/threads/\(percentEncodedPathSegment(id))/trash",
            body: nil,
            as: GmailRawThread.self
        )
    }

    func untrashThread(id: String) async throws {
        _ = try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/threads/\(percentEncodedPathSegment(id))/untrash",
            body: nil,
            as: GmailRawThread.self
        )
    }

    func modifyThread(
        id: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        _ = try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/threads/\(percentEncodedPathSegment(id))/modify",
            body: [
                "addLabelIds": addLabelIDs,
                "removeLabelIds": removeLabelIDs,
            ],
            as: GmailRawThread.self
        )
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/messages/send",
            body: rawMessageBody(raw: raw, threadID: threadID),
            as: GmailSentMessage.self
        )
    }

    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        try await executeJSON(
            method: "POST",
            path: "/gmail/v1/users/me/drafts",
            body: ["message": rawMessageBody(raw: raw, threadID: threadID)],
            as: GmailDraftEnvelope.self
        )
    }

    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        try await executeJSON(
            method: "PUT",
            path: "/gmail/v1/users/me/drafts/\(percentEncodedPathSegment(id))",
            body: [
                "id": id,
                "message": rawMessageBody(raw: raw, threadID: threadID),
            ],
            as: GmailDraftEnvelope.self
        )
    }

    func deleteDraft(id: String) async throws {
        _ = try await executeJSON(
            method: "DELETE",
            path: "/gmail/v1/users/me/drafts/\(percentEncodedPathSegment(id))",
            body: nil,
            as: EmptyGmailResponse.self
        )
    }

    func draftVersion(id: String) async throws -> String? {
        let request = GTLRGmailQuery_UsersDraftsGet.query(withUserId: "me", identifier: id)
        request.fields = "id,message(id)"
        return try await executeDecodable(request, as: GmailDraftEnvelope.self).message?.id
    }

    func fetchVacationSettings() async throws -> VacationSettings {
        let response = try await executeJSON(
            method: "GET",
            path: "/gmail/v1/users/me/settings/vacation",
            body: nil,
            as: GmailVacationSettingsResponse.self
        )
        return response.settings
    }

    func updateVacationSettings(_ settings: VacationSettings) async throws {
        _ = try await executeJSON(
            method: "PUT",
            path: "/gmail/v1/users/me/settings/vacation",
            body: settings.gmailBody,
            as: EmptyGmailResponse.self
        )
    }

    func fetchSendAsIdentities() async throws -> [SendAsIdentity] {
        let response = try await executeJSON(
            method: "GET",
            path: "/gmail/v1/users/me/settings/sendAs",
            body: nil,
            as: GmailSendAsListResponse.self
        )
        return response.sendAs
            .filter(\.isReadyToSend)
            .map(\.identity)
    }

    func updateSignature(email: String, signatureHTML: String) async throws -> SendAsIdentity {
        let response = try await executeJSON(
            method: "PATCH",
            path: "/gmail/v1/users/me/settings/sendAs/\(percentEncodedPathSegment(email))",
            body: ["signature": signatureHTML],
            as: GmailSendAsResponse.self
        )
        return response.identity
    }

    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        let response = try await executeJSON(
            method: "GET",
            path: "/gmail/v1/users/me/messages/\(percentEncodedPathSegment(messageID))/attachments/\(percentEncodedPathSegment(attachmentID))",
            body: nil,
            as: GmailAttachmentResponse.self
        )
        guard let data = response.decodedData else {
            throw GmailServiceError.invalidPayload("invalid attachment data")
        }
        return data
    }
}
