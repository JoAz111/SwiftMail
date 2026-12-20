// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppAuth
import Foundation
import Synchronization

/// Drive the real AppAuth request, redirect, exchange, account check and subsequent
/// refresh flow. The only endpoints here are synthetic Google and memory storage.
enum OfflineGoogleJourney {
    private typealias Failure = OffscreenGoldens.Failure

    final class Credentials: MailCredentialStore {
        private let items = Mutex<[String: (OAuthTokenPair, GoogleMailboxAccess?)]>([:])
        func store(_ tokens: OAuthTokenPair, email: String, accessTokenExpiresAt: Date?, grant: GoogleMailboxAccess?) {
            items.withLock { $0[email.lowercased()] = (tokens, grant) }
        }
        func refreshCredential(email: String) throws -> OAuthRefreshCredential {
            guard let (pair, grant) = items.withLock({ $0[email.lowercased()] }) else { throw Failure("Missing grant") }
            return OAuthRefreshCredential(token: pair.refreshToken, access: grant)
        }
        func accessTokenLookup(email: String) throws -> OAuthAccessTokenLookup {
            guard let pair = items.withLock({ $0[email.lowercased()]?.0 }) else { throw Failure("Missing bearer") }
            return OAuthAccessTokenLookup(token: pair.accessToken, needsRefresh: false)
        }
    }

    static func makeClient(_ credentials: Credentials) -> NativeOAuthClient {
        NativeOAuthClient(tokenStore: credentials, configuration: .init(clientID: nil)) { request in
            let client = request.clientID
            guard request.clientSecret == nil else { throw Failure("Invalid client") }
            if let grant = request.refreshToken {
                guard grant == "offline-\(client)" else { throw Failure("Crossed projects") }
                return OIDTokenResponse(request: request, parameters: [
                    "access_token": "renewed-\(client)" as NSString, "token_type": "Bearer" as NSString,
                    "expires_in": 3600 as NSNumber,
                ])
            }
            guard let name = request.authorizationCode, request.codeVerifier?.isEmpty == false else {
                throw Failure("Missing proof key")
            }
            let now = Int(Date().timeIntervalSince1970)
            let claims = """
            {"iss":"https://accounts.google.com","aud":"\(client)","exp":\(now + 3600),"iat":\(now),"email":"\(name)@example.com","sub":"\(name)"}
            """
            func encode(_ text: String) -> String {
                Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            }
            let header = encode(#"{"alg":"none","typ":"JWT"}"#)
            return OIDTokenResponse(request: request, parameters: [
                "access_token": "initial-\(client)" as NSString, "token_type": "Bearer" as NSString,
                "refresh_token": "offline-\(client)" as NSString, "expires_in": 3600 as NSNumber,
                "id_token": "\(header).\(encode(claims))." as NSString,
            ])
        }
    }

    static func redirect(_ client: NativeOAuthClient, _ access: GoogleMailboxAccess, _ name: String) async throws -> String {
        let start = try await client.startOAuth(access: access)
        let url = URLComponents(string: start.authURL)
        let items = url?.queryItems ?? []
        let scopes = items.first { $0.name == "scope" }?.value ?? ""
        guard let state = items.first(where: { $0.name == "state" })?.value,
              items.first(where: { $0.name == "client_id" })?.value == access.clientID,
              String(access.clientID.split(separator: ".").reversed().joined(separator: ".")) == start.callbackScheme,
              scopes.contains(GoogleMailboxAccess.fullMail) == access.idleEnabled,
              GoogleMailboxAccess.calendarScopes.allSatisfy({ scopes.contains($0) == access.calendarEnabled }),
              scopes.contains("gmail.modify") != access.idleEnabled else { throw Failure("Wrong authorization URL") }
        return "\(start.callbackScheme):/oauth2redirect?code=\(name)&state=\(state)"
    }

    static func run() async throws {
        let store = Credentials()
        let client = makeClient(store)
        var a = MailboxAccess.newAccount()
        a.clientID = "123-a.apps.googleusercontent.com"
        a.idleEnabled = true
        guard a.calendarEnabled else { throw Failure("New Google accounts must request mail and calendar") }
        let b = GoogleMailboxAccess(clientID: "456-b.apps.googleusercontent.com")
        let first = try await client.finishOAuth(callbackURL: redirect(client, a, "one"))
        let second = try await client.finishOAuth(callbackURL: redirect(client, b, "two"))
        let reopened = makeClient(store)
        guard try await reopened.calendarBearer(email: first.email, forceRefresh: false) == "initial-\(a.clientID)" else {
            throw Failure("Calendar was not bound to its mail credential")
        }
        do {
            _ = try await reopened.calendarBearer(email: second.email, forceRefresh: false)
            throw Failure("Mail-only account supplied Calendar credentials")
        } catch ScheduleError.disconnected {}
        let mismatch = try await redirect(reopened, b, "two")
        do {
            _ = try await reopened.finishReconnectOAuth(callbackURL: mismatch, expectedAccountID: first.id)
            throw Failure("Wrong Google account accepted")
        } catch NativeOAuthClientError.accountMismatch {}
        guard try await reopened.access(for: first.email) == a,
              try await reopened.access(for: second.email) == b,
              try await reopened.idleBearer(email: second.email, forceRefresh: false) == nil,
              try await reopened.idleBearer(email: first.email, forceRefresh: true) == "renewed-\(a.clientID)",
              try await reopened.refreshAccessToken(email: second.email) == "renewed-\(b.clientID)" else {
            throw Failure("Project isolation did not survive reopening")
        }
        let replace = try await redirect(reopened, b, "one")
        _ = try await reopened.finishReconnectOAuth(callbackURL: replace, expectedAccountID: first.id)
        guard try await reopened.idleBearer(email: first.email, forceRefresh: false) == nil,
              try await reopened.refreshAccessToken(email: first.email) == "renewed-\(b.clientID)" else {
            throw Failure("Reauthorization did not replace the old grant")
        }
        print("Synthetic OAuth E2E passed. Two clients, restart, refresh, wrong account and replacement.")
    }
}
#endif
