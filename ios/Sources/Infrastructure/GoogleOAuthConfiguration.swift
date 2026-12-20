import Foundation

struct GoogleOAuthConfiguration: Sendable {
    static let clientIDInfoKey = "ZenMailGoogleOAuthClientID"
    static let redirectSchemeInfoKey = "ZenMailGoogleOAuthRedirectScheme"
    static let scopesInfoKey = "ZenMailGoogleOAuthScopes"

    static let defaultScopes = [
        "openid",
        "email",
        "profile",
        "https://www.googleapis.com/auth/gmail.modify",
        "https://www.googleapis.com/auth/gmail.send",
    ]

    let clientID: String
    let redirectScheme: String
    let scopes: [String]
    let authorizationEndpoint: URL
    let tokenEndpoint: URL
    let userInfoEndpoint: URL
    let gmailAPIBaseURL: URL

    var redirectURI: String {
        "\(redirectScheme):/oauth2redirect"
    }

    static func live(bundle: Bundle = .main) throws -> Self {
        try load(infoDictionary: bundle.infoDictionary)
    }

    static func load(infoDictionary: [String: Any]?) throws -> Self {
        guard
            let rawClientID = infoDictionary?[clientIDInfoKey] as? String,
            !rawClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw GoogleOAuthConfigurationError.missingClientID
        }

        let clientID = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedScheme = try redirectScheme(for: clientID)
        let configuredScheme = (infoDictionary?[redirectSchemeInfoKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let redirectScheme = configuredScheme.flatMap { $0.isEmpty ? nil : $0 } ?? derivedScheme

        let registeredSchemes = registeredURLSchemes(in: infoDictionary)
        guard registeredSchemes.contains(redirectScheme) else {
            throw GoogleOAuthConfigurationError.redirectSchemeNotRegistered(redirectScheme)
        }

        let configuredScopes = (infoDictionary?[scopesInfoKey] as? [String])?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let scopes = configuredScopes.flatMap { $0.isEmpty ? nil : $0 } ?? defaultScopes

        return Self(
            clientID: clientID,
            redirectScheme: redirectScheme,
            scopes: scopes,
            authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!,
            userInfoEndpoint: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!,
            gmailAPIBaseURL: URL(string: "https://gmail.googleapis.com/gmail/v1")!
        )
    }

    func authorizationURL(
        pkce: GoogleOAuthPKCE,
        state: String,
        nonce: String,
        loginHint: String?
    ) throws -> URL {
        guard var components = URLComponents(
            url: authorizationEndpoint,
            resolvingAgainstBaseURL: false
        ) else {
            throw GoogleOAuthConfigurationError.invalidAuthorizationEndpoint
        }

        var queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "include_granted_scopes", value: "true"),
        ]
        if let loginHint, !loginHint.isEmpty {
            queryItems.append(URLQueryItem(name: "login_hint", value: loginHint))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw GoogleOAuthConfigurationError.invalidAuthorizationEndpoint
        }
        return url
    }

    private static func redirectScheme(for clientID: String) throws -> String {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else {
            throw GoogleOAuthConfigurationError.malformedClientID
        }

        let clientPrefix = clientID.dropLast(suffix.count)
        guard !clientPrefix.isEmpty else {
            throw GoogleOAuthConfigurationError.malformedClientID
        }
        return "com.googleusercontent.apps.\(clientPrefix)"
    }

    private static func registeredURLSchemes(in infoDictionary: [String: Any]?) -> Set<String> {
        guard let urlTypes = infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] else {
            return []
        }

        return Set(
            urlTypes.flatMap { urlType in
                urlType["CFBundleURLSchemes"] as? [String] ?? []
            }
        )
    }
}

enum GoogleOAuthConfigurationError: Error, Equatable, LocalizedError, Sendable {
    case invalidAuthorizationEndpoint
    case malformedClientID
    case missingClientID
    case redirectSchemeNotRegistered(String)

    var errorDescription: String? {
        switch self {
        case .invalidAuthorizationEndpoint:
            "ZenMail's Google authorization endpoint is invalid."
        case .malformedClientID:
            "ZenMailGoogleOAuthClientID is not a valid Google iOS OAuth client ID."
        case .missingClientID:
            "ZenMailGoogleOAuthClientID is missing from the app's Info.plist."
        case .redirectSchemeNotRegistered(let scheme):
            "The Google OAuth callback scheme \(scheme) is not registered in CFBundleURLTypes."
        }
    }
}
