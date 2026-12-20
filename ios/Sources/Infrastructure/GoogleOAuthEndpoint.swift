import Foundation

struct GoogleOAuthAccount: Equatable, Sendable {
    let id: String
    let email: String
    let displayName: String?
}

enum GoogleOAuthEndpoint {
    static func exchangeAuthorizationCode(
        code: String,
        verifier: String,
        configuration: GoogleOAuthConfiguration,
        session: URLSession
    ) async throws -> GoogleOAuthTokens {
        let payload = try await tokenRequest(
            parameters: [
                "client_id": configuration.clientID,
                "code": code,
                "code_verifier": verifier,
                "grant_type": "authorization_code",
                "redirect_uri": configuration.redirectURI,
            ],
            configuration: configuration,
            session: session
        )

        guard let refreshToken = payload.refreshToken, !refreshToken.isEmpty else {
            throw GoogleOAuthError.missingRefreshToken
        }
        return try payload.tokens(
            preservingRefreshToken: refreshToken,
            preservingIDToken: nil
        )
    }

    static func refresh(
        existing tokens: GoogleOAuthTokens,
        configuration: GoogleOAuthConfiguration,
        session: URLSession
    ) async throws -> GoogleOAuthTokens {
        let payload = try await tokenRequest(
            parameters: [
                "client_id": configuration.clientID,
                "grant_type": "refresh_token",
                "refresh_token": tokens.refreshToken,
            ],
            configuration: configuration,
            session: session
        )
        return try payload.tokens(
            preservingRefreshToken: tokens.refreshToken,
            preservingIDToken: tokens.idToken
        )
    }

    static func fetchAccount(
        accessToken: String,
        configuration: GoogleOAuthConfiguration,
        session: URLSession
    ) async throws -> GoogleOAuthAccount {
        var request = URLRequest(url: configuration.userInfoEndpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GoogleOAuthError.invalidHTTPResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let error = try? JSONDecoder().decode(GoogleOAuthErrorPayload.self, from: data)
            throw GoogleOAuthError.endpointFailure(
                statusCode: httpResponse.statusCode,
                code: error?.error,
                description: error?.errorDescription
            )
        }

        let identity: GoogleUserInfo
        do {
            identity = try JSONDecoder().decode(GoogleUserInfo.self, from: data)
        } catch {
            throw GoogleOAuthError.invalidIdentityResponse
        }

        guard !identity.subject.isEmpty, !identity.email.isEmpty else {
            throw GoogleOAuthError.invalidIdentityResponse
        }
        guard identity.emailVerified != false else {
            throw GoogleOAuthError.unverifiedEmail
        }
        return GoogleOAuthAccount(
            id: identity.subject,
            email: identity.email.lowercased(),
            displayName: identity.name
        )
    }

    private static func tokenRequest(
        parameters: [String: String],
        configuration: GoogleOAuthConfiguration,
        session: URLSession
    ) async throws -> GoogleTokenEndpointPayload {
        var request = URLRequest(url: configuration.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = FormURLEncoder.encode(parameters)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GoogleOAuthError.invalidHTTPResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let error = try? JSONDecoder().decode(GoogleOAuthErrorPayload.self, from: data)
            throw GoogleOAuthError.endpointFailure(
                statusCode: httpResponse.statusCode,
                code: error?.error,
                description: error?.errorDescription
            )
        }

        do {
            return try JSONDecoder().decode(GoogleTokenEndpointPayload.self, from: data)
        } catch {
            throw GoogleOAuthError.invalidTokenResponse
        }
    }
}

private struct GoogleTokenEndpointPayload: Decodable {
    let accessToken: String
    let expiresIn: TimeInterval
    let refreshToken: String?
    let idToken: String?
    let tokenType: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case idToken = "id_token"
        case tokenType = "token_type"
    }

    func tokens(
        preservingRefreshToken: String,
        preservingIDToken: String?
    ) throws -> GoogleOAuthTokens {
        guard
            !accessToken.isEmpty,
            tokenType.caseInsensitiveCompare("Bearer") == .orderedSame,
            expiresIn > 0
        else {
            throw GoogleOAuthError.invalidTokenResponse
        }
        let returnedRefreshToken = refreshToken.flatMap { $0.isEmpty ? nil : $0 }
        return GoogleOAuthTokens(
            accessToken: accessToken,
            refreshToken: returnedRefreshToken ?? preservingRefreshToken,
            idToken: idToken ?? preservingIDToken,
            expirationDate: Date().addingTimeInterval(expiresIn)
        )
    }
}

private struct GoogleUserInfo: Decodable {
    let subject: String
    let email: String
    let emailVerified: Bool?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case subject = "sub"
        case email
        case emailVerified = "email_verified"
        case name
    }
}

private struct GoogleOAuthErrorPayload: Decodable {
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

private enum FormURLEncoder {
    static func encode(_ values: [String: String]) -> Data {
        let body = values.keys.sorted().map { key in
            "\(encodeComponent(key))=\(encodeComponent(values[key] ?? ""))"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    private static func encodeComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

enum GoogleOAuthError: Error, Equatable, LocalizedError, Sendable {
    case authorizationDenied(String?)
    case callbackMissingCode
    case callbackStateMismatch
    case callbackURLMismatch
    case endpointFailure(statusCode: Int, code: String?, description: String?)
    case invalidHTTPResponse
    case invalidIdentityResponse
    case invalidTokenResponse
    case missingRefreshToken
    case presentationAnchorUnavailable
    case sessionAlreadyActive
    case sessionCouldNotStart
    case signInCanceled
    case unverifiedEmail
    case webAuthenticationFailed(String)

    var errorDescription: String? {
        switch self {
        case .authorizationDenied(let reason):
            reason ?? "Google authorization was denied."
        case .callbackMissingCode:
            "Google did not return an authorization code."
        case .callbackStateMismatch:
            "The Google authorization response failed state validation."
        case .callbackURLMismatch:
            "Google returned an unexpected OAuth callback URL."
        case .endpointFailure(_, let code, let description):
            description ?? code ?? "Google's OAuth endpoint rejected the request."
        case .invalidHTTPResponse:
            "Google returned an invalid HTTP response."
        case .invalidIdentityResponse:
            "Google returned an invalid account identity."
        case .invalidTokenResponse:
            "Google returned an invalid OAuth token response."
        case .missingRefreshToken:
            "Google did not return the refresh token required for background mail sync."
        case .presentationAnchorUnavailable:
            "ZenMail could not find a window for Google sign-in."
        case .sessionAlreadyActive:
            "A Google sign-in session is already active."
        case .sessionCouldNotStart:
            "The system could not start the Google sign-in session."
        case .signInCanceled:
            "Google sign-in was canceled."
        case .unverifiedEmail:
            "Google did not verify this account's email address."
        case .webAuthenticationFailed(let message):
            message
        }
    }
}
