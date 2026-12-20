// SPDX-License-Identifier: MIT

import Foundation
import GoogleAPIClientForREST_Gmail

/// Normalize Graph at the network boundary so the reader, HTML sanitizer,
/// local search and action queue use the same representations for both providers.
extension MicrosoftGraph: NativeGmailAccountService {
    func fetchProfile() async throws -> GTLRGmail_Profile {
        let profile = GTLRGmail_Profile()
        profile.emailAddress = account.email
        return profile
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        // Custom Outlook folders do not support Gmail's many-to-many labels.
        GTLRGmail_ListLabelsResponse()
    }

    func fetchSendAsIdentities() async throws -> [SendAsIdentity] {
        [SendAsIdentity(email: account.email, displayName: account.displayName, signatureHTML: "", isPrimary: true)]
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?,
                            historyTypes: [String]) async throws -> GmailRawHistoryPage {
        throw SwiftMailExplicitOperationError.unsupported
    }

    func listRawThreadPage(labelIDs: [String], maxResults: Int?, pageToken: String?,
                           query: String?, includeSpamTrash: Bool) async throws -> GmailRawThreadPage {
        let url: URL
        if let pageToken {
            url = try checkedLink(pageToken)
        } else {
            var path = ["messages"]
            var args = ["$select": "id,conversationId,parentFolderId,bodyPreview",
                        "$top": String(min(maxResults ?? 50, 100))]
            if let label = labelIDs.first, let folder = GraphFolders.standard.first(where: { $0.value == label }) {
                path = ["mailFolders", folder.key, "messages"]
            } else if labelIDs.contains("STARRED") {
                args["$filter"] = "flag/flagStatus eq 'flagged'"
            }
            if let query, query.hasPrefix("rfc822msgid:") {
                let raw = query.dropFirst("rfc822msgid:".count).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                args["$filter"] = "internetMessageId eq '<" + escaped(raw) + ">'"
            } else if let query, !query.isEmpty {
                args["$search"] = "\"" + query.replacingOccurrences(of: "\"", with: " ") + "\""
            } else if args["$filter"] == nil {
                args["$orderby"] = "receivedDateTime desc"
            }
            url = try endpoint(path, args)
        }
        let page = try await request(url)
        guard let rows = page["value"] as? [Object] else { throw ScheduleError.invalid }
        let labels = try await folders.labels(self)
        let threads = rows.compactMap { row -> GmailRawThreadSummary? in
            guard let id = row["conversationId"] as? String else { return nil }
            let folder = labels[row["parentFolderId"] as? String ?? ""]
            if !includeSpamTrash && (folder == "TRASH" || folder == "SPAM") { return nil }
            return GmailRawThreadSummary(id: id, historyId: nil, snippet: row["bodyPreview"] as? String)
        }
        return GmailRawThreadPage(nextPageToken: page["@odata.nextLink"] as? String, threads: threads)
    }

    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        try await send(endpoint(["messages", messageID, "attachments", attachmentID, "$value"]))
    }

    func fetchRawMessage(id: String) async throws -> GmailRawMessage {
        let data = try await request(endpoint(["messages", id], projection(full: true)))
        return try message(data, labels: await folders.labels(self))
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        try await conversation(id, full: true)
    }

    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread {
        try await conversation(id, full: false)
    }

    private func conversation(_ id: String, full: Bool) async throws -> GmailRawThread {
        let rows = try await collection(conversationURL(id, full: full)).items
        let labels = try await folders.labels(self)
        return try thread(id, rows: rows, labels: labels)
    }

    func conversationURL(_ id: String, full: Bool) throws -> URL {
        var args = projection(full: full)
        args["$filter"] = "conversationId eq '" + escaped(id) + "'"
        args["$top"] = full ? "20" : "50"
        return try endpoint(["messages"], args)
    }

    private func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    private func projection(full: Bool) -> [String: String] {
        let base = "id,conversationId,parentFolderId,subject,internetMessageId,receivedDateTime,sentDateTime,from,toRecipients,ccRecipients,bccRecipients,replyTo,bodyPreview,isRead,isDraft,flag"
        var fields = ["$select": base + (full ? ",body,internetMessageHeaders" : "")]
        if full { fields["$expand"] = "attachments($select=id,name,contentType,size,isInline,contentId)" }
        return fields
    }

    func thread(_ id: String, rows: [Object], labels: [String: String]) throws -> GmailRawThread {
        guard !rows.isEmpty, rows.allSatisfy({ $0["conversationId"] as? String == id }) else {
            throw ScheduleError.invalid
        }
        let messages = try rows.map { try message($0, labels: labels) }
        return GmailRawThread(id: id, historyId: nil, messages: messages)
    }

    private func message(_ row: Object, labels: [String: String]) throws -> GmailRawMessage {
        guard let id = row["id"] as? String, let thread = row["conversationId"] as? String,
              let folder = row["parentFolderId"] as? String,
              let rawDate = row["receivedDateTime"] as? String ?? row["sentDateTime"] as? String else {
            throw GmailServiceError.invalidPayload("Missing Outlook message identity or date")
        }
        let date = try Date(rawDate, strategy: .iso8601)
        var tags = [String]()
        if let tag = labels[folder], tag != "ARCHIVE" { tags.append(tag) }
        if row["isRead"] as? Bool == false { tags.append("UNREAD") }
        if (row["flag"] as? Object)?["flagStatus"] as? String == "flagged" { tags.append("STARRED") }
        let body = row["body"] as? Object
        let text = body?["content"] as? String
        let kind = body?["contentType"] as? String == "html" ? "text/html" : "text/plain"
        let part = GmailRawMessagePart(partId: "0", mimeType: kind, filename: nil, headers: nil,
                                       body: nil, parts: nil)
        let attachments = (row["attachments"] as? [Object] ?? []).compactMap(attachment)
        let payload = GmailRawMessagePart(partId: nil, mimeType: "multipart/mixed", filename: nil,
            headers: headers(row), body: nil, parts: [part] + attachments)
        return GmailRawMessage(id: id, threadId: thread, rawLabelIds: tags,
            internalDate: String(Int64(date.timeIntervalSince1970 * 1000)), snippet: row["bodyPreview"] as? String,
            payload: payload, bodyBytes: text.map { Data($0.utf8) })
    }

    private func attachment(_ item: Object) -> GmailRawMessagePart? {
        guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
        let inline = item["isInline"] as? Bool == true
        var headers = [GmailRawHeader(name: "Content-Disposition", value: inline ? "inline" : "attachment")]
        if let cid = item["contentId"] as? String { headers.append(.init(name: "Content-ID", value: cid)) }
        return GmailRawMessagePart(partId: id, mimeType: item["contentType"] as? String, filename: name,
            headers: headers, body: .init(data: nil, attachmentId: id, size: item["size"] as? Int), parts: nil)
    }

    private func headers(_ row: Object) -> [GmailRawHeader] {
        var result = [GmailRawHeader]()
        for (key, name) in [("from", "From"), ("toRecipients", "To"), ("ccRecipients", "Cc"),
                            ("bccRecipients", "Bcc"), ("replyTo", "Reply-To")] {
            let entries = row[key] as? [Object] ?? [row[key] as? Object].compactMap { $0 }
            let values = entries.compactMap { value -> String? in
                guard let contact = value["emailAddress"] as? Object,
                      let email = contact["address"] as? String else { return nil }
                let name = (contact["name"] as? String ?? "").replacingOccurrences(of: "\"", with: "")
                return name.isEmpty ? email : "\"\(name)\" <\(email)>"
            }
            result.append(.init(name: name, value: values.joined(separator: ", ")))
        }
        for item in row["internetMessageHeaders"] as? [Object] ?? [] {
            guard let name = item["name"] as? String, ["in-reply-to", "references"].contains(name.lowercased()),
                  let value = item["value"] as? String else { continue }
            result.append(.init(name: name, value: value))
        }
        result.append(.init(name: "Subject", value: row["subject"] as? String ?? ""))
        result.append(.init(name: "Message-ID", value: row["internetMessageId"] as? String ?? ""))
        return result
    }
}
