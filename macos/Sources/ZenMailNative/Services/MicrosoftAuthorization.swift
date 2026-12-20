// SPDX-License-Identifier: MIT

import AppAuth
import Foundation

extension NativeOAuthClient {
    static let microsoftScheme = "msauth.app.zenmail.native"

    static var microsoftEndpoints: OIDServiceConfiguration {
        OIDServiceConfiguration(
            authorizationEndpoint: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")!,
            tokenEndpoint: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")!)
    }

    static func microsoftScopes(_ grant: MailboxAccess) -> [String] {
        var values = ["User.Read", "Mail.ReadWrite", "Mail.Send"]
        if grant.calendarEnabled { values.append("Calendars.ReadWrite") }
        return values
    }

    static func microsoftRequest(_ grant: MailboxAccess) -> OIDAuthorizationRequest {
        OIDAuthorizationRequest(configuration: microsoftEndpoints, clientId: grant.clientID,
            scopes: ["offline_access"] + microsoftScopes(grant),
            redirectURL: URL(string: microsoftScheme + "://auth")!, responseType: "code",
            additionalParameters: ["prompt": "select_account"])
    }

    static func microsoftAccount(_ token: String, grant: MailboxAccess, scopes: String?,
                                 transport: any GmailHTTPTransport) async throws -> Account {
        if let scopes {
            let granted = Set(scopes.lowercased().split(separator: " ").map {
                String($0.split(separator: "/").last ?? $0)
            })
            guard microsoftScopes(grant).allSatisfy({ granted.contains($0.lowercased()) }) else {
                throw NativeOAuthClientError.oauthDenied
            }
        }
        let url = URL(string: "https://graph.microsoft.com/v1.0/me?$select=id,displayName,mail,userPrincipalName")!
        let response = try await transport.send(.init(method: "GET", url: url,
            headers: ["Authorization": "Bearer " + token], body: nil))
        struct Profile: Decodable { let id: String; let displayName, mail, userPrincipalName: String? }
        guard response.statusCode == 200 else { throw NativeOAuthClientError.oauthDenied }
        let profile = try JSONDecoder().decode(Profile.self, from: response.body)
        guard !profile.id.isEmpty, let address = EmailAddress(profile.mail ?? profile.userPrincipalName ?? "") else {
            throw NativeOAuthClientError.missingIdentity
        }
        return Account(id: "ms:" + profile.id, email: address.value,
                       displayName: profile.displayName, avatarColor: "#377BC0")
    }
}
