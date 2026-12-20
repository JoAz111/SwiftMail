// SPDX-License-Identifier: MIT

import AppAuth
import Foundation
import Security

extension NativeOAuthClient {
    struct Configuration: Sendable {
        private static let defaultScopes = [
            "https://www.googleapis.com/auth/gmail.modify",
            "https://www.googleapis.com/auth/gmail.send",
            "https://www.googleapis.com/auth/gmail.settings.basic",
            "openid",
            "email",
            "profile",
        ]

        var clientID: String?
        var authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
        var scopes: [String]
        var redirectPath = "/oauth2redirect"
        var legacyCallbackScheme = "dev.swiftmail.app"

        init(
            clientID: String?,
            authorizationEndpoint: URL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL = URL(string: "https://oauth2.googleapis.com/token")!,
            scopes: [String] = Self.defaultScopes,
            redirectPath: String = "/oauth2redirect",
            legacyCallbackScheme: String = "dev.swiftmail.app"
        ) {
            self.clientID = clientID
            self.authorizationEndpoint = authorizationEndpoint
            self.tokenEndpoint = tokenEndpoint
            self.scopes = scopes
            self.redirectPath = redirectPath
            self.legacyCallbackScheme = legacyCallbackScheme
        }

        static func live(
            environment: [String: String] = ProcessInfo.processInfo.environment,
            bundleInfo: [String: Any]? = Bundle.main.infoDictionary
        ) -> Self {
            Self(
                clientID: environment["SWIFTMAIL_CLIENT_ID"]
                    ?? environment["SWIFTMAIL_DEV_CLIENT_ID"]
                    ?? bundledClientID(from: bundleInfo)
            )
        }

        static func bundledClientID(from bundleInfo: [String: Any]?) -> String? {
            guard let urlTypes = bundleInfo?["CFBundleURLTypes"] as? [[String: Any]] else {
                return nil
            }
            for urlType in urlTypes {
                guard let schemes = urlType["CFBundleURLSchemes"] as? [String] else { continue }
                for scheme in schemes {
                    if let clientID = clientID(fromCallbackScheme: scheme) {
                        return clientID
                    }
                }
            }
            return nil
        }

        private static func clientID(fromCallbackScheme scheme: String) -> String? {
            let prefix = "com.googleusercontent.apps."
            guard scheme.hasPrefix(prefix) else { return nil }
            let clientPrefix = scheme.dropFirst(prefix.count)
            guard !clientPrefix.isEmpty else { return nil }
            return "\(clientPrefix).apps.googleusercontent.com"
        }
    }
}
