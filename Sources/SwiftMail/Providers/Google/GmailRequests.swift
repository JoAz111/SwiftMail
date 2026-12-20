// SPDX-License-Identifier: MIT

import Foundation
import GoogleAPIClientForREST_Gmail
import Security

extension GmailService {
    func execute<Response: GTLRObject>(_ query: GTLRQuery, as responseType: Response.Type) async throws -> Response {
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

    func executeDecodable<Response: Decodable>(_ query: GTLRQuery, as responseType: Response.Type) async throws -> Response {
        let accessToken = try await accessToken()
        let request = try await makeRequest(for: query, accessToken: accessToken)
        let response = try await send(request)

        guard !response.body.isEmpty else {
            throw GmailServiceError.invalidPayload("empty response body")
        }

        return try JSONDecoder().decode(responseType, from: response.body)
    }

    func executeJSON<Response: Decodable>(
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

    func executeObjectJSON<Response: GTLRObject>(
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
            AppLog.auth.error("token refresh requires reauthentication for \(self.account.email, privacy: .private(mask: .hash)): NativeOAuthClientError")
            throw GmailServiceError.reauthRequired(account.email)
        } catch let error as CancellationError {
            throw error
        } catch {
            AppLog.auth.error("proactive token refresh failed for \(self.account.email, privacy: .private(mask: .hash)): \(OAuthTokenStoreError.diagnostic(error), privacy: .public)")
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

    func validatedMaxResults(_ value: Int) throws -> UInt {
        guard value >= 0 else {
            throw GmailServiceError.invalidMaxResults(value)
        }
        return UInt(value)
    }

    func send(_ request: GmailHTTPRequest, isRetry: Bool = false) async throws -> GmailHTTPResponse {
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
                    AppLog.auth.error("token refresh requires reauthentication for \(self.account.email, privacy: .private(mask: .hash)): NativeOAuthClientError")
                    throw GmailServiceError.reauthRequired(account.email)
                } catch let error as CancellationError {
                    throw error
                } catch {
                    if !(error is CancellationError) {
                        AppLog.auth.error("token refresh failed for \(self.account.email, privacy: .private(mask: .hash)): \(OAuthTokenStoreError.diagnostic(error), privacy: .public)")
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

    func rawMessageBody(raw: String, threadID: String?) -> [String: Any] {
        var body: [String: Any] = ["raw": raw]
        if let threadID {
            body["threadId"] = threadID
        }
        return body
    }

    func percentEncodedPathSegment(_ value: String) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        return value.utf8.map { byte in
            if unreserved.contains(byte) {
                return String(UnicodeScalar(byte))
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }

    func makeThreadListQuery(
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
