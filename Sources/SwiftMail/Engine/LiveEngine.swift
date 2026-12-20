// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    convenience init() throws {
        let folders = GraphFolders()
        let tokenStore = OAuthTokenStore()
        let accountLifecycle = AccountLifecycleBarrier()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            accountLifecycle: accountLifecycle
        )
        let persistence = try MailPersistenceController()
        self.init(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailIdle: GmailIdle(bearer: { account, force in
                try await oauthClient.idleBearer(email: account.email, forceRefresh: force)
            }),
            gmailServiceFactory: { account in
                if account.isMicrosoft {
                    return MicrosoftGraph(account: account, oauth: oauthClient, folders: folders)
                }
                return GmailService(
                    account: account,
                    tokenStore: tokenStore,
                    tokenRefresher: { email in try await oauthClient.refreshAccessToken(email: email) }
                )
            },
            accountLifecycle: accountLifecycle
        )
    }

    convenience init(inMemory: Bool) throws {
        let folders = GraphFolders()
        let tokenStore = OAuthTokenStore()
        let accountLifecycle = AccountLifecycleBarrier()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            accountLifecycle: accountLifecycle
        )
        let persistence = try MailPersistenceController(inMemory: inMemory)
        self.init(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { account in
                if account.isMicrosoft {
                    return MicrosoftGraph(account: account, oauth: oauthClient, folders: folders)
                }
                return GmailService(
                    account: account,
                    tokenStore: tokenStore,
                    tokenRefresher: { email in try await oauthClient.refreshAccessToken(email: email) }
                )
            },
            accountLifecycle: accountLifecycle
        )
    }
}
