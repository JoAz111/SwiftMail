import Foundation

struct GoogleHTTPResponse: Equatable, Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

actor GoogleAccessTokenProvider {
    private let account: String
    private let configuration: GoogleOAuthConfiguration
    private let tokenStore: any GoogleOAuthTokenStoring
    private let session: URLSession
    private var cachedTokens: GoogleOAuthTokens?
    private var refreshTask: Task<GoogleOAuthTokens, Error>?

    init(
        account: String,
        configuration: GoogleOAuthConfiguration,
        tokenStore: any GoogleOAuthTokenStoring,
        session: URLSession = .shared
    ) {
        self.account = account
        self.configuration = configuration
        self.tokenStore = tokenStore
        self.session = session
    }

    func accessToken(rejecting rejectedAccessToken: String? = nil) async throws -> String {
        let current = try await currentTokens()
        let wasRejected = rejectedAccessToken == current.accessToken
        if !wasRejected, current.hasUsableAccessToken() {
            return current.accessToken
        }

        if let refreshTask {
            let refreshed = try await refreshTask.value
            cachedTokens = refreshed
            return refreshed.accessToken
        }

        let configuration = configuration
        let session = session
        let tokenStore = tokenStore
        let account = account
        let task = Task {
            let refreshed = try await GoogleOAuthEndpoint.refresh(
                existing: current,
                configuration: configuration,
                session: session
            )
            try await tokenStore.save(refreshed, for: account)
            return refreshed
        }
        refreshTask = task

        do {
            let refreshed = try await task.value
            refreshTask = nil
            cachedTokens = refreshed
            return refreshed.accessToken
        } catch {
            refreshTask = nil
            throw error
        }
    }

    func forgetCachedTokens() {
        cachedTokens = nil
    }

    private func currentTokens() async throws -> GoogleOAuthTokens {
        if let cachedTokens {
            return cachedTokens
        }
        let tokens = try await tokenStore.load(for: account)
        cachedTokens = tokens
        return tokens
    }
}

struct GoogleAuthenticatedTransport: Sendable {
    private let tokenProvider: GoogleAccessTokenProvider
    private let session: URLSession
    private let allowedHosts: Set<String>

    init(
        tokenProvider: GoogleAccessTokenProvider,
        session: URLSession = .shared,
        allowedHosts: Set<String> = ["gmail.googleapis.com", "www.googleapis.com"]
    ) {
        self.tokenProvider = tokenProvider
        self.session = session
        self.allowedHosts = allowedHosts
    }

    func send(_ request: URLRequest) async throws -> GoogleHTTPResponse {
        try validate(request)

        let accessToken = try await tokenProvider.accessToken()
        let firstResponse = try await send(request, accessToken: accessToken)
        guard firstResponse.statusCode == 401 else {
            return firstResponse
        }

        let refreshedAccessToken = try await tokenProvider.accessToken(
            rejecting: accessToken
        )
        return try await send(request, accessToken: refreshedAccessToken)
    }

    private func send(
        _ request: URLRequest,
        accessToken: String
    ) async throws -> GoogleHTTPResponse {
        var authorizedRequest = request
        authorizedRequest.setValue(
            "Bearer \(accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        if authorizedRequest.value(forHTTPHeaderField: "Accept") == nil {
            authorizedRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        }

        let (data, response) = try await session.data(for: authorizedRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GoogleAuthenticatedTransportError.invalidHTTPResponse
        }

        return GoogleHTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: httpResponse.allHeaderFields.reduce(into: [:]) { headers, entry in
                guard let name = entry.key as? String else { return }
                headers[name] = String(describing: entry.value)
            },
            body: data
        )
    }

    private func validate(_ request: URLRequest) throws {
        guard
            let url = request.url,
            url.scheme?.lowercased() == "https",
            let host = url.host?.lowercased()
        else {
            throw GoogleAuthenticatedTransportError.invalidRequestURL
        }
        guard allowedHosts.contains(host) else {
            throw GoogleAuthenticatedTransportError.untrustedHost(host)
        }
    }
}

enum GoogleAuthenticatedTransportError: Error, Equatable, Sendable {
    case invalidHTTPResponse
    case invalidRequestURL
    case untrustedHost(String)
}
