// SPDX-License-Identifier: MIT
//
// This file adapts Gmail profile, mail, draft, settings, and attachment endpoints to native
// models. It owns authenticated request construction and one-shot token refresh, not sync policy.

import Foundation
import GoogleAPIClientForREST_Gmail

actor GmailService {
    /// GTLR delivers `request(for:)` completions on `callbackQueue`, which
    /// defaults to main. Gmail request construction never needs the UI thread.
    private static let gtlrCallbackQueue = DispatchQueue(
        label: "com.swiftmail.gmail.gtlr-callbacks",
        qos: .utility
    )

    /// The headers `GmailMessageParser` reads. Metadata-format fetches ask
    /// Gmail for exactly these (`metadataHeaders`), so a row costs its parsed
    /// fields rather than every Received/DKIM/ARC line.
    static let metadataHeaderNames = [
        "Message-ID", "In-Reply-To", "References", "From", "Reply-To",
        "To", "Cc", "Bcc", "Subject", "Date",
    ]

    let account: Account
    let tokenStore: OAuthTokenStore
    let transport: any GmailHTTPTransport
    let service: GTLRGmailService
    let tokenRefresher: (@Sendable (String) async throws -> String)?

    init(
        account: Account,
        tokenStore: OAuthTokenStore = OAuthTokenStore(),
        transport: any GmailHTTPTransport = URLSessionGmailHTTPTransport(),
        tokenRefresher: (@Sendable (String) async throws -> String)? = nil
    ) {
        self.account = account
        self.tokenStore = tokenStore
        self.transport = transport
        self.service = GTLRGmailService()
        self.service.callbackQueue = Self.gtlrCallbackQueue
        self.tokenRefresher = tokenRefresher
    }

    func fetchProfile() async throws -> GTLRGmail_Profile {
        try await execute(
            GTLRGmailQuery_UsersGetProfile.query(withUserId: "me"),
            as: GTLRGmail_Profile.self
        )
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        try await execute(
            GTLRGmailQuery_UsersLabelsList.query(withUserId: "me"),
            as: GTLRGmail_ListLabelsResponse.self
        )
    }

    func fetchLabel(id: String) async throws -> GTLRGmail_Label {
        try await execute(
            GTLRGmailQuery_UsersLabelsGet.query(withUserId: "me", identifier: id),
            as: GTLRGmail_Label.self
        )
    }

    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label {
        try await executeObjectJSON(
            method: "POST",
            path: "/gmail/v1/users/me/labels",
            body: [
                "name": name,
                "labelListVisibility": "labelShow",
                "messageListVisibility": "show",
                "color": [
                    "backgroundColor": backgroundColor,
                    "textColor": textColor,
                ],
            ],
            as: GTLRGmail_Label.self
        )
    }

    func updateLabelColor(
        id: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label {
        try await executeObjectJSON(
            method: "PATCH",
            path: "/gmail/v1/users/me/labels/\(percentEncodedPathSegment(id))",
            body: [
                "color": [
                    "backgroundColor": backgroundColor,
                    "textColor": textColor,
                ],
            ],
            as: GTLRGmail_Label.self
        )
    }

    func deleteLabel(id: String) async throws {
        _ = try await executeJSON(
            method: "DELETE",
            path: "/gmail/v1/users/me/labels/\(percentEncodedPathSegment(id))",
            body: nil,
            as: EmptyGmailResponse.self
        )
    }

    func listThreads(
        labelIDs: [String] = [],
        maxResults: Int? = nil,
        pageToken: String? = nil,
        query: String? = nil,
        includeSpamTrash: Bool = false
    ) async throws -> GTLRGmail_ListThreadsResponse {
        let request = try makeThreadListQuery(
            labelIDs: labelIDs,
            maxResults: maxResults,
            pageToken: pageToken,
            query: query,
            includeSpamTrash: includeSpamTrash
        )
        return try await execute(request, as: GTLRGmail_ListThreadsResponse.self)
    }

    func fetchThread(id: String, format: String = kGTLRGmailFormatFull) async throws -> GTLRGmail_Thread {
        let request = GTLRGmailQuery_UsersThreadsGet.query(withUserId: "me", identifier: id)
        request.format = format
        return try await execute(request, as: GTLRGmail_Thread.self)
    }

    func listRawThreadPage(
        labelIDs: [String] = [],
        maxResults: Int? = nil,
        pageToken: String? = nil,
        query: String? = nil,
        includeSpamTrash: Bool = false
    ) async throws -> GmailRawThreadPage {
        let request = try makeThreadListQuery(
            labelIDs: labelIDs,
            maxResults: maxResults,
            pageToken: pageToken,
            query: query,
            includeSpamTrash: includeSpamTrash
        )
        return try await executeDecodable(request, as: GmailRawThreadPage.self)
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        let request = GTLRGmailQuery_UsersThreadsGet.query(withUserId: "me", identifier: id)
        request.format = kGTLRGmailFormatFull
        return try await executeDecodable(request, as: GmailRawThread.self)
    }

    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread {
        let request = GTLRGmailQuery_UsersThreadsGet.query(withUserId: "me", identifier: id)
        request.format = kGTLRGmailFormatMetadata
        request.metadataHeaders = Self.metadataHeaderNames
        return try await executeDecodable(request, as: GmailRawThread.self)
    }

    func fetchRawMessage(id: String) async throws -> GmailRawMessage {
        let request = GTLRGmailQuery_UsersMessagesGet.query(withUserId: "me", identifier: id)
        request.format = kGTLRGmailFormatFull
        return try await executeDecodable(request, as: GmailRawMessage.self)
    }

    func listRawDraftPage(
        rfcMessageID: String,
        pageToken: String? = nil
    ) async throws -> GmailRawDraftPage {
        let request = GTLRGmailQuery_UsersDraftsList.query(withUserId: "me")
        request.q = "rfc822msgid:\(rfcMessageID)"
        request.pageToken = pageToken
        return try await executeDecodable(request, as: GmailRawDraftPage.self)
    }

    func listRawDraftPage(pageToken: String? = nil) async throws -> GmailRawDraftPage {
        let request = GTLRGmailQuery_UsersDraftsList.query(withUserId: "me")
        request.maxResults = 100
        request.pageToken = pageToken
        return try await executeDecodable(request, as: GmailRawDraftPage.self)
    }

    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope {
        let request = GTLRGmailQuery_UsersDraftsGet.query(withUserId: "me", identifier: id)
        // Opening a Gmail-created draft needs its editable body and attachment
        // tree, not only reconciliation headers.
        request.format = kGTLRGmailFormatFull
        return try await executeDecodable(request, as: GmailDraftEnvelope.self)
    }

    func listHistory(
        startHistoryID: UInt64,
        labelID: String? = nil,
        maxResults: Int? = nil,
        pageToken: String? = nil,
        historyTypes: [String] = []
    ) async throws -> GTLRGmail_ListHistoryResponse {
        let request = GTLRGmailQuery_UsersHistoryList.query(withUserId: "me")
        request.startHistoryId = startHistoryID
        request.labelId = labelID
        if let maxResults {
            request.maxResults = try validatedMaxResults(maxResults)
        }
        request.pageToken = pageToken
        request.historyTypes = historyTypes.isEmpty ? nil : historyTypes.sorted()
        return try await execute(request, as: GTLRGmail_ListHistoryResponse.self)
    }

    func listRawHistoryPage(
        startHistoryID: UInt64,
        pageToken: String? = nil,
        historyTypes: [String] = ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"]
    ) async throws -> GmailRawHistoryPage {
        let request = GTLRGmailQuery_UsersHistoryList.query(withUserId: "me")
        request.startHistoryId = startHistoryID
        request.pageToken = pageToken
        request.historyTypes = historyTypes.isEmpty ? nil : historyTypes.sorted()
        return try await executeDecodable(request, as: GmailRawHistoryPage.self)
    }
}
