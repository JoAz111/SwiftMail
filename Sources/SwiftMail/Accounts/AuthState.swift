// SPDX-License-Identifier: MIT

// Coordinates authentication presentation and account selection for SwiftUI.
// OAuth protocol details and token storage remain behind `SwiftMailEngine` and
// `OAuthPresenter`; this state object only owns user-visible progress and errors.

import AuthenticationServices
import Foundation
import Observation

@Observable
@MainActor
final class AuthState {
    typealias OAuthAuthenticator = @MainActor (URL, String) async throws -> URL

    private(set) var grantRevision = 0
    var accounts: [Account] = []
    /// The account the UI shows. During a switch it leads `engineAccountID`
    /// so the target account's cached mailbox paints immediately.
    var activeAccountID: Account.ID?
    /// The account the engine has confirmed as active. Reads that the engine
    /// scopes to its active account are only valid once this matches.
    private(set) var engineAccountID: Account.ID?
    var isAuthenticating = false
    private(set) var accountLifecycleBusy = false
    var lastError: String?
    private(set) var reauthError: String?
    private(set) var reauthNeeded: Set<Account.ID> = []
    var isSignedIn: Bool { !accounts.isEmpty }
    var reauthAccounts: [Account] {
        accounts.filter { reauthNeeded.contains($0.id) }
    }

    /// The account driving the visible mailbox; first account until the
    /// backend reports otherwise (its default active account).
    var activeAccount: Account? {
        accounts.first { $0.id == activeAccountID } ?? accounts.first
    }

    private let engine: SwiftMailEngine
    private let authenticate: OAuthAuthenticator
    private let startsEngineAutomatically: Bool
    private var engineStarted = false
    private var engineStartFlight: (id: UInt64, task: Task<Bool, Never>)?
    private var engineStartSequence: UInt64 = 0
    /// Engine switches run one at a time so the last choice always wins.
    private var engineSwitchTail: Task<Void, Never>?
    private var switchSequence: UInt64 = 0

    init(
        engine: SwiftMailEngine,
        authenticate: OAuthAuthenticator? = nil,
        startsEngineAutomatically: Bool = true
    ) {
        self.engine = engine
        self.startsEngineAutomatically = startsEngineAutomatically
        if let authenticate {
            self.authenticate = authenticate
        } else {
            let presenter = OAuthPresenter()
            self.authenticate = { url, callbackScheme in
                try await presenter.authenticate(url: url, callbackScheme: callbackScheme)
            }
        }
    }

    /// Publishes the accounts read by the launch snapshot so the first frame
    /// can be the mailbox; `refresh()` reconciles them afterwards.
    func seedLaunchAccounts(_ accounts: [Account], activeAccountID: Account.ID) {
        guard self.accounts.isEmpty, self.activeAccountID == nil else { return }
        self.accounts = accounts
        self.activeAccountID = activeAccountID
        engineAccountID = activeAccountID
    }

    /// Reads accounts and the active account. Assigns only changed values, so
    /// reconciling a launch seed with identical data publishes nothing.
    func refresh() async {
        let fetchedAccounts: [Account]
        do {
            fetchedAccounts = try await engine.accounts()
        } catch {
            if !(error is CancellationError) {
                AppLog.auth.error("startup account read failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            fetchedAccounts = []
        }
        if accounts != fetchedAccounts { accounts = fetchedAccounts }
        reauthNeeded.formIntersection(Set(accounts.map(\.id)))
        let fetchedActiveAccountID: Account.ID?
        do {
            fetchedActiveAccountID = try await engine.activeAccountID() ?? accounts.first?.id
        } catch {
            if !(error is CancellationError) {
                AppLog.auth.error("startup active account read failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            fetchedActiveAccountID = accounts.first?.id
        }
        if activeAccountID != fetchedActiveAccountID { activeAccountID = fetchedActiveAccountID }
        if engineAccountID != fetchedActiveAccountID { engineAccountID = fetchedActiveAccountID }
        // Runs at launch and again after each sign-in (signIn ends in refresh),
        // so background sync starts for every account, including one just added.
        if startsEngineAutomatically {
            await startEngineIfSignedIn()
        }
    }

    func startEngineIfSignedIn() async {
        guard isSignedIn, !engineStarted else { return }
        if let engineStartFlight {
            _ = await engineStartFlight.task.value
            return
        }

        engineStartSequence &+= 1
        let flightID = engineStartSequence
        let engine = self.engine
        let task = Task { @MainActor in
            do {
                try await engine.start()
                return true
            } catch {
                if !(error is CancellationError) {
                    AppLog.auth.error("startup engine start failed: \(String(describing: type(of: error)), privacy: .public)")
                }
                return false
            }
        }
        engineStartFlight = (flightID, task)
        let started = await task.value
        guard engineStartFlight?.id == flightID else { return }
        engineStartFlight = nil
        if started {
            engineStarted = true
        }
    }

    /// Repoint the UI to another account at once, then the backend. The UI
    /// shows the target's cached mailbox while the engine switch runs; on
    /// failure it returns to the account the engine is still on and the
    /// error is surfaced.
    func switchAccount(to account: Account) async {
        guard account.id != activeAccountID else { return }
        switchSequence &+= 1
        let sequence = switchSequence
        activeAccountID = account.id
        let previousSwitch = engineSwitchTail
        let engine = self.engine
        let completion = Task { @MainActor [weak self] in
            await previousSwitch?.value
            do {
                try await engine.switchAccount(id: account.id)
                guard let self else { return }
                self.engineAccountID = account.id
                guard self.switchSequence == sequence else { return }
                self.lastError = nil
            } catch {
                guard let self, self.switchSequence == sequence else { return }
                self.activeAccountID = self.engineAccountID
                self.lastError = error.localizedDescription
            }
        }
        engineSwitchTail = completion
        await completion.value
    }

    @discardableResult
    func signIn(access: GoogleMailboxAccess? = nil) async -> Bool {
        guard !isAuthenticating, !accountLifecycleBusy else { return false }
        isAuthenticating = true; lastError = nil
        defer { isAuthenticating = false }
        do {
            let req: OAuthRequest
            if let access { req = try await engine.startOAuth(access: access) }
            else { req = try await engine.startOAuth() }
            guard let url = URL(string: req.authURL) else {
                lastError = "Couldn’t start sign-in. Try again."
                return false
            }
            let callback = try await authenticate(url, req.callbackScheme)
            _ = try await engine.finishOAuth(callbackURL: callback.absoluteString)
            await refresh()
            return true
        } catch let err as ASWebAuthenticationSessionError where err.code == .canceledLogin {
            // user dismissed the system auth sheet — not an error
            return false
        } catch is CancellationError {
            // user cancelled — no error surfaced
            return false
        } catch let err as NSError where err.code == CocoaError.userCancelled.rawValue {
            // sheet dismissed
            return false
        } catch {
            AppLog.auth.error("sign-in failed: \(String(describing: type(of: error)), privacy: .public)")
            lastError = "Couldn’t sign in. Check your client ID and account permissions."
            return false
        }
    }

    /// Uses the same globally serialized OAuth path as first-account sign-in.
    @discardableResult
    func addAccount(access: GoogleMailboxAccess? = nil) async -> Bool {
        guard !isAuthenticating, !accountLifecycleBusy else { return false }
        return await signIn(access: access)
    }

    func googleAccess(for account: Account) async throws -> GoogleMailboxAccess {
        try await engine.googleAccess(accountID: account.id)
    }

    /// Removes an account only through the engine lifecycle transaction. UI
    /// state changes after the engine returns its immutable committed result.
    @discardableResult
    func removeAccount(id: Account.ID) async -> [Account]? {
        guard accounts.contains(where: { $0.id == id }),
              !accountLifecycleBusy,
              !isAuthenticating
        else { return nil }
        accountLifecycleBusy = true
        defer { accountLifecycleBusy = false }
        do {
            let result = try await engine.removeAccount(id: id)
            accounts = result.accounts
            activeAccountID = result.activeAccountID
            engineAccountID = result.activeAccountID
            reauthNeeded.remove(id)
            lastError = nil
            return result.accounts
        } catch is CancellationError {
            return nil
        } catch {
            AppLog.auth.error("account removal failed: \(String(describing: type(of: error)), privacy: .public)")
            lastError = error is AccountHasUnfinishedWork
                ? "Finish syncing or discard local drafts and resolve queued mail in Outbox before removing this account."
                : "Couldn’t remove this account. Try again."
            return nil
        }
    }

    func handleEngineEvent(_ event: EngineEvent) {
        guard event.kind == .reauthRequired,
              let accountID = event.accountID,
              accounts.contains(where: { $0.id == accountID })
        else { return }
        reauthNeeded.insert(accountID)
    }

    /// Runs the existing system OAuth flow without signing out other accounts.
    /// Duplicate clicks for the same account are ignored while its sheet is up.
    func reconnect(account: Account) async {
        guard reauthNeeded.contains(account.id) else { return }
        _ = await runReconnect(account: account)
    }

    func runReconnect(account: Account, access: GoogleMailboxAccess? = nil) async -> Bool {
        guard accounts.contains(where: { $0.id == account.id }),
              !isAuthenticating,
              !accountLifecycleBusy
        else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        lastError = nil
        reauthError = nil

        do {
            let grant: GoogleMailboxAccess
            if let access { grant = access }
            else { grant = try await googleAccess(for: account) }
            let request = try await engine.startOAuth(access: grant)
            guard let url = URL(string: request.authURL) else {
                throw ReconnectError.invalidAuthorizationURL
            }
            let callback = try await authenticate(url, request.callbackScheme)
            let reconnectedAccount = try await engine.finishReconnectOAuth(
                callbackURL: callback.absoluteString,
                expectedAccountID: account.id
            )
            guard reconnectedAccount.id == account.id else {
                throw SwiftMailEngineReconnectError.accountMismatch
            }
            reauthNeeded.remove(account.id)
            if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                accounts[index] = reconnectedAccount
                grantRevision &+= 1
            }
            do {
                try await engine.resumeSync(accountID: account.id)
            } catch {
                reauthNeeded.insert(account.id)
                throw error
            }
            return true
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Dismissing the system sheet keeps the banner actionable.
        } catch is CancellationError {
            // Cooperative cancellation is not a user-facing failure.
        } catch let error as NSError where error.code == CocoaError.userCancelled.rawValue {
            // Dismissing the system sheet keeps the banner actionable.
        } catch SwiftMailEngineReconnectError.accountMismatch {
            setReconnectMismatchError()
        } catch {
            let message = "Couldn’t reconnect this account. Try again."
            reauthError = message
            lastError = message
        }
        return false
    }

    private func setReconnectMismatchError() {
        let message = "The reconnected account did not match. Try again."
        reauthError = message
        lastError = message
    }
}

private enum ReconnectError: Error {
    case invalidAuthorizationURL
}
