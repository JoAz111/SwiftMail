// SPDX-License-Identifier: MIT

// Reads everything a returning user's first mailbox frame needs in one launch
// pass (accounts, active account, onboarding flag, first Inbox page, unread
// badge) and seeds the stores from it. The existing launch chain still runs
// afterwards as idempotent background reconciliation.

import Foundation

/// The first-frame state read once at launch.
struct LaunchSnapshot: Equatable, Sendable {
    let accounts: [Account]
    let activeAccountID: Account.ID?
    let onboardingCompleted: Bool
    /// Newest Inbox page of the active account; empty without an account.
    let inbox: MailThreadPage
    let unreadInboxCount: Int

    /// Reads the snapshot at `.userInitiated`: the user is waiting on this
    /// frame, so it must not queue behind utility work. Returns nil when the
    /// local store cannot be read; launch then falls back to the existing chain.
    ///
    /// - Parameter engine: Engine whose local projection is read (no Gmail work).
    static func read(from engine: any SwiftMailEngine) async -> LaunchSnapshot? {
        await Task.detached(priority: .userInitiated) {
            try? await readLocally(from: engine)
        }.value
    }

    private static func readLocally(from engine: any SwiftMailEngine) async throws -> LaunchSnapshot {
        let accounts = try await engine.accounts()
        let onboardingCompleted = (try? await engine.metaValue(key: "onboarding_completed")) == "1"
        guard !accounts.isEmpty else {
            return LaunchSnapshot(
                accounts: [],
                activeAccountID: nil,
                onboardingCompleted: onboardingCompleted,
                inbox: MailThreadPage(threads: [], hasMore: false),
                unreadInboxCount: 0
            )
        }
        let activeAccountID = try await engine.activeAccountID() ?? accounts.first?.id
        let inbox = try await engine.localThreadPage(
            in: .inbox,
            direction: .newest,
            limit: MailStore.threadPageSize
        )
        // An authoritative remote count must never gate the first cached page.
        let localCount: Int?
        if let activeAccountID {
            localCount = try? await engine.localUnreadInboxCount(accountID: activeAccountID)
        } else {
            localCount = nil
        }
        let unreadInboxCount = localCount ?? inbox.threads.lazy.filter(\.isUnread).count
        return LaunchSnapshot(
            accounts: accounts,
            activeAccountID: activeAccountID,
            onboardingCompleted: onboardingCompleted,
            inbox: inbox,
            unreadInboxCount: unreadInboxCount
        )
    }

    /// Seeds auth, onboarding, and the Inbox in one main-actor turn so the
    /// next frame can be the mailbox. Stores that already loaded keep their
    /// state; the seed never replaces newer data.
    @MainActor
    func apply(auth: AuthState, settings: SettingsStore, store: MailStore) {
        if !settings.onboardingLoaded {
            settings.onboardingCompleted = onboardingCompleted
            settings.onboardingLoaded = true
        }
        guard let activeAccountID,
              let account = accounts.first(where: { $0.id == activeAccountID })
        else { return }
        // The store first, so the account change AuthState publishes finds
        // the store already on this account and treats it as a no-op.
        store.seedLaunchInbox(
            accountID: activeAccountID,
            email: account.email,
            page: inbox,
            unreadInboxCount: unreadInboxCount
        )
        auth.seedLaunchAccounts(accounts, activeAccountID: activeAccountID)
    }
}
