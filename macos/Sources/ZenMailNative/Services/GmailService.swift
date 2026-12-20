// SPDX-License-Identifier: MIT
//
// This file adapts Gmail profile, mail, draft, settings, and attachment endpoints to native
// models. It owns authenticated request construction and one-shot token refresh, not sync policy.

import Foundation
import GoogleAPIClientForREST_Gmail
import Security

actor GmailService {
    /// GTLR delivers `request(for:)` completions on `callbackQueue`, which
    /// defaults to main. Gmail request construction never needs the UI thread.
    private static let gtlrCallbackQueue = DispatchQueue(
        label: "com.zenmail.gmail.gtlr-callbacks",
        qos: .utility
    )

    /// The headers `GmailMessageParser` reads. Metadata-format fetches ask
    /// Gmail for exactly these (`metadataHeaders`), so a row costs its parsed
    /// fields rather than every Received/DKIM/ARC line.
    static let metadataHeaderNames = [
        "Message-ID", "In-Reply-To", "References", "From", "Reply-To",
        "To", "Cc", "Bcc", "Subject", "Date",
    ]

    private let account: Account
    private let tokenStore: OAuthTokenStore
    private let transport: any GmailHTTPTransport
    private let service: GTLRGmailService
    private let tokenRefresher: (@Sendable (String) async throws -> String)?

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

    private func execute<Response: GTLRObject>(_ query: GTLRQuery, as responseType: Response.Type) async throws -> Response {
        let accessToken = try await accessToken()
        let request = try await makeRequest(for: query, accessToken: accessToken)
        let response = try await send(request)

        guard !response.body.isEmpty else {
            throw GmailServiceError.invalidPayload("empty response body")
        }

        let jsonObject = try JSONSerialization.jsonObject(with: response.body)
        guard let json = jsonObject as? [String: Any] else {
            throw GmailServiceError.invalidPayload("expected top-level JSON object")
        }

        return responseType.init(json: json, objectClassResolver: service.objectClassResolver)
    }

    private func executeDecodable<Response: Decodable>(_ query: GTLRQuery, as responseType: Response.Type) async throws -> Response {
        let accessToken = try await accessToken()
        let request = try await makeRequest(for: query, accessToken: accessToken)
        let response = try await send(request)

        guard !response.body.isEmpty else {
            throw GmailServiceError.invalidPayload("empty response body")
        }

        return try JSONDecoder().decode(responseType, from: response.body)
    }

    private func executeJSON<Response: Decodable>(
        method: String,
        path: String,
        body: [String: Any]?,
        as responseType: Response.Type
    ) async throws -> Response {
        let accessToken = try await accessToken()
        let jsonBody = try body.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        let request = try makeJSONRequest(
            method: method,
            path: path,
            accessToken: accessToken,
            body: jsonBody
        )
        let response = try await send(request)

        if response.body.isEmpty {
            if responseType == EmptyGmailResponse.self {
                return EmptyGmailResponse() as! Response
            }
            throw GmailServiceError.invalidPayload("empty response body")
        }

        return try JSONDecoder().decode(responseType, from: response.body)
    }

    private func executeObjectJSON<Response: GTLRObject>(
        method: String,
        path: String,
        body: [String: Any],
        as responseType: Response.Type
    ) async throws -> Response {
        let accessToken = try await accessToken()
        let request = try makeJSONRequest(
            method: method,
            path: path,
            accessToken: accessToken,
            body: JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        )
        let response = try await send(request)

        guard !response.body.isEmpty else {
            throw GmailServiceError.invalidPayload("empty response body")
        }
        let jsonObject = try JSONSerialization.jsonObject(with: response.body)
        guard let json = jsonObject as? [String: Any] else {
            throw GmailServiceError.invalidPayload("expected top-level JSON object")
        }
        return responseType.init(json: json, objectClassResolver: service.objectClassResolver)
    }

    /// Returns a bearer token for the next request. A token inside its
    /// expiry margin is refreshed before use, so hourly expiry costs one
    /// refresh instead of a 401, a refresh, and a retry. The refresher
    /// single-flights per account; if it fails transiently the current
    /// token is still tried and the 401 path remains the backstop.
    private func accessToken() async throws -> String {
        let lookup = try accessTokenLookup()
        guard lookup.needsRefresh, let tokenRefresher else { return lookup.token }
        do {
            return try await tokenRefresher(account.email)
        } catch NativeOAuthClientError.reauthenticationRequired {
            ZenLog.auth.error("token refresh requires reauthentication for \(self.account.email, privacy: .private(mask: .hash)): NativeOAuthClientError")
            throw GmailServiceError.reauthRequired(account.email)
        } catch let error as CancellationError {
            throw error
        } catch {
            ZenLog.auth.error("proactive token refresh failed for \(self.account.email, privacy: .private(mask: .hash)): \(OAuthTokenStoreError.diagnostic(error), privacy: .public)")
            return lookup.token
        }
    }

    private func accessTokenLookup() throws -> OAuthAccessTokenLookup {
        guard !account.email.isEmpty else {
            throw GmailServiceError.missingAccount
        }

        do {
            return try tokenStore.accessTokenLookup(email: account.email)
        } catch OAuthTokenStoreError.keychain(let status) where status == errSecItemNotFound {
            throw GmailServiceError.missingTokens(account.email)
        } catch OAuthTokenStoreError.keychain(let status) {
            throw GmailServiceError.tokenLookupFailed(status)
        } catch {
            throw GmailServiceError.tokenLookupFailed(errSecInternalError)
        }
    }

    private func validatedMaxResults(_ value: Int) throws -> UInt {
        guard value >= 0 else {
            throw GmailServiceError.invalidMaxResults(value)
        }
        return UInt(value)
    }

    private func send(_ request: GmailHTTPRequest, isRetry: Bool = false) async throws -> GmailHTTPResponse {
        let response: GmailHTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw GmailServiceError.transportFailed(redactedTransportContext(for: error))
        }
        let outcome = GmailRequestClassifier.classify(response)

        guard outcome == .success else {
            if outcome == .authFailed, !isRetry, let tokenRefresher {
                tokenStore.invalidateCachedAccessToken(email: account.email)
                let fresh: String?
                do {
                    fresh = try await tokenRefresher(account.email)
                } catch NativeOAuthClientError.reauthenticationRequired {
                    ZenLog.auth.error("token refresh requires reauthentication for \(self.account.email, privacy: .private(mask: .hash)): NativeOAuthClientError")
                    throw GmailServiceError.reauthRequired(account.email)
                } catch let error as CancellationError {
                    throw error
                } catch {
                    if !(error is CancellationError) {
                        ZenLog.auth.error("token refresh failed for \(self.account.email, privacy: .private(mask: .hash)): \(OAuthTokenStoreError.diagnostic(error), privacy: .public)")
                    }
                    fresh = nil
                }
                if let fresh {
                    var retryHeaders = request.headers
                    retryHeaders["Authorization"] = "Bearer \(fresh)"
                    let retryRequest = GmailHTTPRequest(
                        method: request.method,
                        url: request.url,
                        headers: retryHeaders,
                        body: request.body,
                        priority: request.priority
                    )
                    return try await send(retryRequest, isRetry: true)
                }
            }
            throw GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: outcome,
                statusCode: response.statusCode,
                summary: GmailRequestClassifier.sanitizedSummary(for: response)
            ))
        }

        return response
    }

    private func makeRequest(for query: GTLRQuery, accessToken: String) async throws -> GmailHTTPRequest {
        let urlRequest = await withCheckedContinuation { continuation in
            service.request(for: query) { request in
                continuation.resume(returning: request)
            }
        }
        guard let url = urlRequest.url else {
            throw GmailServiceError.invalidRequest("missing URL")
        }

        var headers = urlRequest.allHTTPHeaderFields ?? [:]
        headers["Authorization"] = "Bearer \(accessToken)"
        headers["Accept"] = headers["Accept"] ?? "application/json"

        return GmailHTTPRequest(
            method: urlRequest.httpMethod,
            url: url,
            headers: headers,
            body: urlRequest.httpBody,
            priority: GmailRequestPriority(taskPriority: Task.currentPriority)
        )
    }

    private func makeJSONRequest(
        method: String,
        path: String,
        accessToken: String,
        body: Data?
    ) throws -> GmailHTTPRequest {
        guard let url = URL(string: "https://gmail.googleapis.com\(path)") else {
            throw GmailServiceError.invalidRequest("missing URL")
        }

        var headers = [
            "Accept": "application/json",
            "Authorization": "Bearer \(accessToken)",
            "Content-Type": "application/json",
        ]
        // Same agent GTLR puts on its own requests. It ends in "(gzip)",
        // which Google servers look for before gzip-encoding responses.
        headers["User-Agent"] = service.requestUserAgent

        return GmailHTTPRequest(
            method: method,
            url: url,
            headers: headers,
            body: body,
            priority: GmailRequestPriority(taskPriority: Task.currentPriority)
        )
    }

    private func redactedTransportContext(for error: any Error) -> String {
        String(reflecting: type(of: error))
    }

    private func rawMessageBody(raw: String, threadID: String?) -> [String: Any] {
        var body: [String: Any] = ["raw": raw]
        if let threadID {
            body["threadId"] = threadID
        }
        return body
    }

    private func percentEncodedPathSegment(_ value: String) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        return value.utf8.map { byte in
            if unreserved.contains(byte) {
                return String(UnicodeScalar(byte))
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }

    private func makeThreadListQuery(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) throws -> GTLRGmailQuery_UsersThreadsList {
        let request = GTLRGmailQuery_UsersThreadsList.query(withUserId: "me")
        request.labelIds = labelIDs.isEmpty ? nil : labelIDs
        if let maxResults {
            request.maxResults = try validatedMaxResults(maxResults)
        }
        request.pageToken = pageToken
        request.q = query
        if includeSpamTrash {
            request.includeSpamTrash = true
        }
        return request
    }
}

private struct EmptyGmailResponse: Decodable {}

private struct GmailVacationSettingsResponse: Decodable {
    let enableAutoReply: Bool?
    let responseSubject: String?
    let responseBodyHtml: String?
    let restrictToContacts: Bool?
    let restrictToDomain: Bool?
    let startTime: Int64?
    let endTime: Int64?

    var settings: VacationSettings {
        VacationSettings(
            enabled: enableAutoReply ?? false,
            subject: responseSubject ?? "",
            bodyHTML: responseBodyHtml ?? "",
            contactsOnly: restrictToContacts ?? false,
            domainOnly: restrictToDomain ?? false,
            startDate: startTime.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) },
            endDate: endTime.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) }
        )
    }
}

private struct GmailSendAsListResponse: Decodable {
    let sendAs: [GmailSendAsResponse]
}

private struct GmailSendAsResponse: Decodable {
    let sendAsEmail: String
    let displayName: String?
    let signature: String?
    let isPrimary: Bool?
    let verificationStatus: String?

    /// Gmail returns custom aliases before their owner verifies them. Those
    /// pending aliases cannot send mail, so they must not surface in the From
    /// picker or the local identity cache. Primary addresses omit this field.
    var isReadyToSend: Bool {
        verificationStatus != "pending"
    }

    var identity: SendAsIdentity {
        SendAsIdentity(
            email: sendAsEmail,
            displayName: displayName?.isEmpty == true ? nil : displayName,
            signatureHTML: signature ?? "",
            isPrimary: isPrimary ?? false
        )
    }
}

private struct GmailAttachmentResponse: Decodable {
    let data: String

    var decodedData: Data? {
        Base64URL.decode(data)
    }
}

private extension VacationSettings {
    var gmailBody: [String: Any] {
        var body: [String: Any] = [
            "enableAutoReply": enabled,
            "restrictToContacts": contactsOnly,
            "restrictToDomain": domainOnly,
        ]
        if !subject.isEmpty {
            body["responseSubject"] = subject
        }
        if !bodyHTML.isEmpty {
            body["responseBodyHtml"] = bodyHTML
        }
        if let startDate {
            body["startTime"] = Int64(startDate.timeIntervalSince1970 * 1_000)
        }
        if let endDate {
            body["endTime"] = Int64(endDate.timeIntervalSince1970 * 1_000)
        }
        return body
    }
}

struct GmailRequestFailure: Equatable, Sendable {
    let outcome: GmailRequestOutcome
    let statusCode: Int
    let summary: String
}

enum GmailServiceError: Error, Equatable, Sendable {
    case missingAccount
    case missingTokens(String)
    case tokenLookupFailed(OSStatus)
    case invalidMaxResults(Int)
    case invalidBatchModifyMessageCount(Int)
    case invalidRequest(String)
    case invalidPayload(String)
    case requestFailed(GmailRequestFailure)
    case transportFailed(String)
    case reauthRequired(String)

    var engineStatus: SyncStatus? {
        switch self {
        case .requestFailed(let failure) where failure.outcome == .authFailed:
            return .loginFailed
        case .reauthRequired:
            return .loginFailed
        case .requestFailed(let failure) where failure.outcome == .clockMismatch:
            return .clockMismatch
        default:
            return nil
        }
    }
}

extension GmailServiceError: LocalizedError, CustomStringConvertible {
    var description: String {
        errorDescription ?? "Gmail service error."
    }

    var errorDescription: String? {
        switch self {
        case .missingAccount:
            "Missing Gmail account."
        case .missingTokens(let email):
            "Missing Gmail tokens for \(email)."
        case .tokenLookupFailed(let status):
            "Gmail token lookup failed with status \(status)."
        case .invalidMaxResults(let value):
            "Invalid maxResults value: \(value)."
        case .invalidBatchModifyMessageCount:
            "invalidBatchModifyMessageCount"
        case .invalidRequest(let reason):
            "Invalid Gmail request: \(reason)."
        case .invalidPayload(let reason):
            "Invalid Gmail payload: \(reason)."
        case .requestFailed(let failure):
            "Gmail request failed: \(failure.summary)"
        case .transportFailed(let context):
            "Gmail transport failed before a response was received (\(context))."
        case .reauthRequired:
            "Google authorization must be renewed."
        }
    }
}
