// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

extension MicrosoftGraph: NativeGmailActionService, NativeGmailSendService {
    func trashThread(id: String) async throws {
        try await modifyThread(id: id, addLabelIDs: ["TRASH"], removeLabelIDs: ["INBOX"])
    }

    func untrashThread(id: String) async throws {
        try await modifyThread(id: id, addLabelIDs: ["INBOX"], removeLabelIDs: ["TRASH"])
    }

    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        try await asMailAction {
            let rows = try await collection(conversationURL(id, full: false)).items
            let ids = try rows.map { row -> String in
                guard let key = row["id"] as? String else { throw ScheduleError.invalid }
                return key
            }
            try await mutate(ids, added: addLabelIDs, removed: removeLabelIDs)
        }
    }

    func batchModifyMessages(ids: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        try await asMailAction { try await mutate(ids, added: addLabelIDs, removed: removeLabelIDs) }
    }

    private func asMailAction(_ work: () async throws -> Void) async throws {
        do { try await work() }
        catch ProviderSyncError.throttled(let delay) {
            let date = Date().addingTimeInterval(delay)
            throw GmailServiceError.requestFailed(.init(outcome: .retryAfter(date), statusCode: 429,
                                                        summary: "Outlook requested a retry"))
        } catch is URLError {
            throw GmailServiceError.transportFailed("Outlook is offline")
        } catch ScheduleError.unavailable {
            throw GmailServiceError.transportFailed("Outlook is unavailable")
        }
    }

    private func mutate(_ ids: [String], added: [String], removed: [String]) async throws {
        let flags = Set(added + removed)
        guard flags.isSubset(of: ["INBOX", "SPAM", "TRASH", "UNREAD", "STARRED"]) else {
            throw SwiftMailExplicitOperationError.unsupported
        }
        var fields: Object = [:]
        if flags.contains("UNREAD") { fields["isRead"] = removed.contains("UNREAD") }
        if flags.contains("STARRED") {
            fields["flag"] = ["flagStatus": added.contains("STARRED") ? "flagged" : "notFlagged"]
        }
        for id in ids {
            try Task.checkCancellation()
            if !fields.isEmpty {
                _ = try await request(endpoint(["messages", id]), method: "PATCH", body: fields)
            }
            if !flags.isDisjoint(with: ["INBOX", "SPAM", "TRASH"]) {
                try await move(id, added: added, removed: removed)
            }
        }
    }

    private func move(_ id: String, added: [String], removed: [String]) async throws {
        let current = try await request(endpoint(["messages", id], ["$select": "parentFolderId,isDraft"]))
        guard let folder = current["parentFolderId"] as? String else { throw ScheduleError.invalid }
        let label = try await folders.labels(self)[folder]
        let destination: String
        if added.contains("TRASH") {
            guard label != "TRASH" else { return }
            destination = "deleteditems"
        } else if added.contains("SPAM") {
            guard label != "SPAM", label != "SENT", label != "DRAFT" else { return }
            destination = "junkemail"
        } else if added.contains("INBOX") {
            guard label == "ARCHIVE" || label == "SPAM" || label == "TRASH" else { return }
            destination = "inbox"
        } else if removed.contains("INBOX"), label == "INBOX" {
            destination = "archive"
        } else { return }
        _ = try await request(endpoint(["messages", id, "move"]), method: "POST",
                              body: ["destinationId": destination])
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        guard let bytes = Base64URL.decode(raw) else { throw GmailServiceError.invalidPayload("Invalid MIME") }
        let draft = try await request(endpoint(["messages"]), method: "POST", mime: bytes.base64EncodedData())
        guard let id = draft["id"] as? String, draft["isDraft"] as? Bool == true else {
            throw GmailServiceError.invalidPayload("Outlook did not return a draft")
        }
        _ = try await send(endpoint(["messages", id, "send"]), method: "POST")
        // A 202 only acknowledges the request. Confirm the immutable ID in
        // Sent before retiring the local send intent. Never repeat the POST.
        for delay in [0, 350, 900] {
            if delay != 0 { try await Task.sleep(for: .milliseconds(delay)) }
            do {
                let fields = ["$select": "id,conversationId,isDraft,parentFolderId"]
                let sent = try await request(endpoint(["messages", id], fields))
                if let parent = sent["parentFolderId"] as? String,
                   let thread = sent["conversationId"] as? String, sent["isDraft"] as? Bool == false,
                   try await folders.labels(self)[parent] == "SENT" {
                    return GmailSentMessage(id: id, threadId: thread, labelIds: ["SENT"])
                }
            } catch ProviderSyncError.missing { continue }
        }
        throw SwiftMailExplicitOperationError.reconciliationRequired
    }
}
