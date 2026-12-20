// SPDX-License-Identifier: MIT

import AppAuth
import Foundation
import Security

extension NativeOAuthClient {
    static func googleAccount(_ tokenResponse: OIDTokenResponse, grant: MailboxAccess,
                              request: OIDAuthorizationRequest) throws -> Account {
        guard let idTokenString = tokenResponse.idToken else { throw NativeOAuthClientError.missingTokenPayload }
        guard let idToken = OIDIDToken(idTokenString: idTokenString) else {
            throw NativeOAuthClientError.invalidIdentityToken
        }
        try Self.validateIDTokenClaims(idToken, clientID: grant.clientID)
        // OAuth allows omission of scope when all requested scopes were granted.
        if grant.idleEnabled, let granted = tokenResponse.scope,
           !granted.split(separator: " ").contains(Substring(GoogleMailboxAccess.fullMail)) {
            throw NativeOAuthClientError.oauthDenied
        }
        if grant.calendarEnabled, let granted = tokenResponse.scope {
            // A partial reconnect must not replace a working mail grant.
            let required = (request.scope ?? "").split(separator: " ").filter { $0.hasPrefix("https://") }
            guard Set(granted.split(separator: " ")).isSuperset(of: required) else {
                throw NativeOAuthClientError.oauthDenied
            }
        }
        guard let email = idToken.claims["email"] as? String, !email.isEmpty else {
            throw NativeOAuthClientError.missingIdentity
        }
        let displayName = idToken.claims["name"] as? String
        let subject = (idToken.claims["sub"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let accountID = subject ?? email.lowercased()
        return Account(id: accountID, email: email, displayName: displayName, avatarColor: "#505058")
    }

    func parsedCallbackURL(_ callbackURL: String) throws -> URL {
        guard let url = URL(string: callbackURL) else {
            throw NativeOAuthClientError.invalidCallback
        }
        return url
    }

    func matchesExpectedRedirect(_ rawCallbackURL: String, callback: URL, expected: URL?) -> Bool {
        guard
            let expected,
            let callbackComponents = URLComponents(url: callback, resolvingAgainstBaseURL: false),
            let expectedComponents = URLComponents(url: expected, resolvingAgainstBaseURL: false),
            callbackComponents.scheme?.lowercased() == expectedComponents.scheme?.lowercased(),
            callbackComponents.path == expectedComponents.path
        else {
            return false
        }

        if expected.scheme == Self.microsoftScheme {
            return callbackComponents.host == "auth" && callbackComponents.port == nil &&
                callbackComponents.user == nil && callbackComponents.password == nil && callbackComponents.fragment == nil
        }
        guard callbackComponents.host == nil,
              callbackComponents.user == nil,
              callbackComponents.password == nil,
              callbackComponents.port == nil else {
            return false
        }

        let schemePrefix = "\(expected.scheme?.lowercased() ?? ""):"
        guard rawCallbackURL.lowercased().hasPrefix(schemePrefix) else {
            return false
        }
        let suffix = rawCallbackURL.dropFirst(schemePrefix.count)
        return !suffix.hasPrefix("//")
    }

    func parsedQueryItems(from callback: URL) throws -> [String: String] {
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
            throw NativeOAuthClientError.invalidCallback
        }

        var queryItems: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if queryItems.updateValue(item.value ?? "", forKey: item.name) != nil {
                throw NativeOAuthClientError.invalidCallback
            }
        }
        return queryItems
    }

    static func validateIDTokenClaims(
        _ idToken: OIDIDToken,
        clientID: String,
        minimumRemainingLifetime: TimeInterval = 0
    ) throws {
        let claims = idToken.claims
        guard let issuer = claims["iss"] as? String,
              issuer == "https://accounts.google.com" || issuer == "accounts.google.com",
              audienceMatches(claims["aud"], clientID: clientID),
              let expiry = numericDate(claims["exp"]),
              expiry > Date().addingTimeInterval(minimumRemainingLifetime).timeIntervalSince1970
        else {
            throw NativeOAuthClientError.invalidIdentityToken
        }
    }

    static func audienceMatches(_ value: Any?, clientID: String) -> Bool {
        if let audience = value as? String {
            return audience == clientID
        }
        if let audiences = value as? [String] {
            return audiences.contains(clientID)
        }
        if let audiences = value as? [Any] {
            return audiences.contains { ($0 as? String) == clientID }
        }
        return false
    }

    static func numericDate(_ value: Any?) -> TimeInterval? {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            return TimeInterval(string)
        }
        return nil
    }

    static func liveExchange(_ request: OIDTokenRequest) async throws -> OIDTokenResponse {
        try await withCheckedThrowingContinuation { continuation in
            OIDAuthorizationService.perform(request) { response, error in
                if let response {
                    continuation.resume(returning: response)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: NativeOAuthClientError.tokenExchangeFailed("unknown error"))
                }
            }
        }
    }

    static func redactedTokenExchangeError(_ error: Error) -> String {
        let nsError = error as NSError
        var parts = [nsError.localizedDescription]
        if let response = nsError.userInfo[OIDOAuthErrorResponseErrorKey] as? [String: Any] {
            if let code = response[OIDOAuthErrorFieldError] {
                parts.append(String(describing: code))
            }
            if let description = response[OIDOAuthErrorFieldErrorDescription] {
                parts.append(String(describing: description))
            }
        }
        return redactOAuthSecrets(parts.joined(separator: " "))
    }

    static func isPermanentRefreshRejection(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard
            nsError.domain == OIDOAuthTokenErrorDomain,
            let response = nsError.userInfo[OIDOAuthErrorResponseErrorKey] as? [String: Any],
            let code = response[OIDOAuthErrorFieldError] as? String
        else {
            return false
        }
        return code == "invalid_grant" || code == "unauthorized_client"
    }

    static func redactOAuthSecrets(_ message: String) -> String {
        var redacted = message
        for key in ["access_token", "refresh_token", "id_token"] {
            redacted = redacted.replacingOccurrences(
                of: #""\#(key)"\s*:\s*"[^"]+""#,
                with: #""\#(key)":"REDACTED""#,
                options: .regularExpression
            )
        }
        return redacted
    }
}
