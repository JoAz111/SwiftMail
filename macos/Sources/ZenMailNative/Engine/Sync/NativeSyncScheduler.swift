// SPDX-License-Identifier: MIT

// Schedules serialized multi-account synchronization at focus-aware intervals and allows
// immediate manual triggers to join an existing pass. Actual Gmail/persistence sync work
// is injected, keeping timing policy independently testable.

import Foundation

protocol NativeSyncTimer: Sendable {
    func sleep(for interval: TimeInterval) async throws
    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws
}

extension NativeSyncTimer {
    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws {
        try await sleep(for: interval)
    }
}

struct TaskNativeSyncTimer: NativeSyncTimer {
    func sleep(for interval: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, interval) * 1_000_000_000))
    }

    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws {
        try await Task.sleep(
            for: .seconds(max(0, interval)),
            tolerance: .seconds(max(0, tolerance)),
            clock: .continuous
        )
    }
}

struct SyncCadence: Equatable, Sendable {
    let interval: TimeInterval
    let tolerance: TimeInterval

    static func resolve(
        isFocused: Bool,
        isVisible: Bool,
        isEnergyConstrained: Bool = false,
        focusedInterval: TimeInterval = 15,
        backgroundInterval: TimeInterval = 120,
        constrainedFocusedInterval: TimeInterval = 60,
        constrainedBackgroundInterval: TimeInterval = 300,
        focusedTolerance: TimeInterval = 3,
        backgroundTolerance: TimeInterval = 45,
        constrainedFocusedTolerance: TimeInterval = 15,
        constrainedBackgroundTolerance: TimeInterval = 120
    ) -> SyncCadence {
        if isFocused && isVisible {
            return isEnergyConstrained
                ? SyncCadence(interval: constrainedFocusedInterval, tolerance: constrainedFocusedTolerance)
                : SyncCadence(interval: focusedInterval, tolerance: focusedTolerance)
        }
        return isEnergyConstrained
            ? SyncCadence(interval: constrainedBackgroundInterval, tolerance: constrainedBackgroundTolerance)
            : SyncCadence(interval: backgroundInterval, tolerance: backgroundTolerance)
    }
}

actor NativeSyncScheduler {
    private struct SyncRun {
        let id: UInt64
        let target: Account.ID?
        let task: Task<Void, Error>
    }

    private let focusedInterval: TimeInterval
    private let backgroundInterval: TimeInterval
    private let focusedTolerance: TimeInterval
    private let backgroundTolerance: TimeInterval
    private let constrainedFocusedInterval: TimeInterval
    private let constrainedBackgroundInterval: TimeInterval
    private let constrainedFocusedTolerance: TimeInterval
    private let constrainedBackgroundTolerance: TimeInterval
    private let isFocused: @Sendable () -> Bool
    private let isVisible: @Sendable () -> Bool
    private let isEnergyConstrained: @Sendable () -> Bool
    private let timer: any NativeSyncTimer
    private var loopTask: Task<Void, Never>?
    private var currentRun: SyncRun?
    private var nextRunID: UInt64 = 0
    private var pausedAccountIDs: Set<Account.ID> = []
    private var accountsProvider: (@Sendable () async throws -> [Account])?
    private var sync: (@Sendable (Account) async throws -> Void)?
    private var idle: GmailIdle?
    private var listeners: [Account.ID: (generation: UUID, task: Task<Void, Never>)] = [:]
    private var online = true
    private var sleeping = false
    private var pending: Set<Account.ID> = []
    private var catchUpAll = false
    private var drain: Task<Void, Never>?

    init(
        focusedInterval: TimeInterval = 15,
        backgroundInterval: TimeInterval = 120,
        constrainedFocusedInterval: TimeInterval = 60,
        constrainedBackgroundInterval: TimeInterval = 300,
        focusedTolerance: TimeInterval = 3,
        backgroundTolerance: TimeInterval = 45,
        constrainedFocusedTolerance: TimeInterval = 15,
        constrainedBackgroundTolerance: TimeInterval = 120,
        isFocused: @escaping @Sendable () -> Bool = { true },
        isVisible: @escaping @Sendable () -> Bool = { true },
        isEnergyConstrained: @escaping @Sendable () -> Bool = { false },
        timer: any NativeSyncTimer = TaskNativeSyncTimer()
    ) {
        self.focusedInterval = focusedInterval
        self.backgroundInterval = backgroundInterval
        self.focusedTolerance = focusedTolerance
        self.backgroundTolerance = backgroundTolerance
        self.constrainedFocusedInterval = constrainedFocusedInterval
        self.constrainedBackgroundInterval = constrainedBackgroundInterval
        self.constrainedFocusedTolerance = constrainedFocusedTolerance
        self.constrainedBackgroundTolerance = constrainedBackgroundTolerance
        self.isFocused = isFocused
        self.isVisible = isVisible
        self.isEnergyConstrained = isEnergyConstrained
        self.timer = timer
    }

    func start(
        accountsProvider: @escaping @Sendable () async throws -> [Account],
        idle: GmailIdle? = nil,
        sync: @escaping @Sendable (Account) async throws -> Void
    ) async {
        stop()
        self.accountsProvider = accountsProvider
        self.sync = sync
        self.idle = idle
        // Background heartbeat work runs at `.utility` regardless of the
        // (often main-actor, user-initiated) caller; a caller that awaits a
        // pass escalates it for that wait only.
        loopTask = Task(priority: .utility) { [weak self] in
            await self?.runLoop()
        }
        do {
            try await triggerNow(accountsProvider: accountsProvider, sync: sync)
        } catch is CancellationError {
            // Expected task cancellation stays quiet.
        } catch {
            ZenLog.sync.error("initial sync pass failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    func triggerNow() async throws {
        guard let accountsProvider, let sync else { return }
        try await triggerNow(accountsProvider: accountsProvider, sync: sync, targetAccountID: nil)
    }

    func triggerNow(
        accountsProvider: @escaping @Sendable () async throws -> [Account],
        sync: @escaping @Sendable (Account) async throws -> Void
    ) async throws {
        try await triggerNow(accountsProvider: accountsProvider, sync: sync, targetAccountID: nil)
    }

    /// Pauses future work for an account. The paused bit is set before this
    /// waits for the shared pass, so callers returning from this method know
    /// no work for the account remains in flight.
    func pause(accountID: Account.ID) async throws {
        pauseFromCurrentRun(accountID: accountID)
        try await currentRun?.task.value
    }

    /// Used only by code already executing inside the scheduler's current
    /// pass. Awaiting `currentRun` there would make the task await itself.
    func pauseFromCurrentRun(accountID: Account.ID) {
        pausedAccountIDs.insert(accountID)
        invalidateListener(accountID)
    }

    func resumeAndTrigger(accountID: Account.ID) async throws {
        guard let accountsProvider, let sync else { return }
        // Keep the account filtered from any full-provider run already in
        // flight. Once no run owns the slot, removing the pause and installing
        // the targeted run happen without an actor suspension between them.
        while let existingRun = currentRun {
            try await existingRun.task.value
            if currentRun?.id == existingRun.id {
                currentRun = nil
            }
        }

        pausedAccountIDs.remove(accountID)
        invalidateListener(accountID)
        let run = beginRun(
            accountsProvider: accountsProvider,
            sync: sync,
            targetAccountID: accountID
        )
        do {
            try await waitForRun(run)
        } catch {
            pauseFromCurrentRun(accountID: accountID)
            throw error
        }
    }

    func isPaused(accountID: Account.ID) -> Bool {
        pausedAccountIDs.contains(accountID)
    }

    /// Discards lifecycle quarantine without starting a targeted run.
    func clearPause(accountID: Account.ID) {
        pausedAccountIDs.remove(accountID)
    }

    func accountChanged(_ id: Account.ID) {
        invalidateListener(id)
        pausedAccountIDs.remove(id)
        enqueue(id)
    }

    func connectivity(online: Bool? = nil, sleeping: Bool? = nil) {
        let wasAvailable = self.online && !self.sleeping
        if let online { self.online = online }
        if let sleeping { self.sleeping = sleeping }
        let available = self.online && !self.sleeping
        guard available != wasAvailable else { return }
        if available { enqueue(nil) }
        else { cancelListeners() }
    }

    private var repairs: [Account.ID: Task<Void, Never>] = [:]

    func continueRepair(_ id: Account.ID) {
        guard online, !sleeping, !pausedAccountIDs.contains(id), !isEnergyConstrained() else { return }
        repairs[id]?.cancel()
        repairs[id] = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.resumeRepair(id)
        }
    }

    private func resumeRepair(_ id: Account.ID) {
        guard !Task.isCancelled else { return }
        repairs[id] = nil
        enqueue(id)
    }

    private func invalidateListener(_ id: Account.ID) {
        repairs.removeValue(forKey: id)?.cancel()
        listeners.removeValue(forKey: id)?.task.cancel()
        pending.remove(id)
    }

    private func cancelListeners() {
        for task in repairs.values { task.cancel() }
        repairs.removeAll()
        for listener in listeners.values { listener.task.cancel() }
        listeners.removeAll()
        drain?.cancel()
        drain = nil
        pending.removeAll()
        catchUpAll = false
    }

    private func startListeners(_ accounts: [Account]) {
        guard let idle, online, !sleeping, !Task.isCancelled else { return }
        let ids = Set(accounts.map(\.id))
        for id in listeners.keys where !ids.contains(id) { invalidateListener(id) }
        for account in accounts where listeners[account.id] == nil && !pausedAccountIDs.contains(account.id) {
            let id = account.id
            let generation = UUID()
            let task = Task(priority: .utility) { [weak self] in
                await idle.listen(account: account) { [weak self] in
                    await self?.receivedHint(id, generation: generation)
                }
            }
            // A disabled account keeps a completed task until settings change.
            // This avoids Keychain reads on every heartbeat.
            listeners[id] = (generation, task)
        }
    }

    private func receivedHint(_ id: Account.ID, generation: UUID) {
        guard listeners[id]?.generation == generation else { return }
        enqueue(id)
    }

    /// Remove a hint only when installing its pass. A hint received while
    /// history.list is in flight must survive for a subsequent cursor read.
    private func enqueue(_ id: Account.ID?) {
        guard online, !sleeping, sync != nil else { return }
        if let id { pending.insert(id) } else { catchUpAll = true }
        guard drain == nil else { return }
        drain = Task(priority: .utility) { [weak self] in
            await self?.drainHints()
        }
    }

    private func drainHints() async {
        defer { if !Task.isCancelled { drain = nil } }
        while !Task.isCancelled && (catchUpAll || !pending.isEmpty) {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            while let busy = currentRun {
                _ = await busy.task.result
                if Task.isCancelled { return }
                if currentRun?.id == busy.id { currentRun = nil }
            }
            guard !Task.isCancelled, let accountsProvider, let sync, online, !sleeping else { return }
            let target: Account.ID?
            if catchUpAll {
                catchUpAll = false
                pending.removeAll()
                target = nil
            } else if let id = pending.popFirst() {
                target = id
            } else { return }
            let run = beginRun(accountsProvider: accountsProvider, sync: sync, targetAccountID: target)
            do { try await waitForRun(run) }
            catch is CancellationError { return }
            catch { ZenLog.sync.error("Gmail catch-up failed. Scheduled sync will retry.") }
        }
    }

    private func triggerNow(
        accountsProvider: @escaping @Sendable () async throws -> [Account],
        sync: @escaping @Sendable (Account) async throws -> Void,
        targetAccountID: Account.ID?
    ) async throws {
        while let run = currentRun {
            try await waitForRun(run)
            // A targeted IMAP pass cannot satisfy a poll of all accounts.
            if run.target == nil || run.target == targetAccountID { return }
        }
        let run = beginRun(
            accountsProvider: accountsProvider,
            sync: sync,
            targetAccountID: targetAccountID
        )
        try await waitForRun(run)
    }

    /// Installs a run synchronously on the actor. Callers can change pause
    /// state immediately before this without opening an interleaving window.
    private func beginRun(
        accountsProvider: @escaping @Sendable () async throws -> [Account],
        sync: @escaping @Sendable (Account) async throws -> Void,
        targetAccountID: Account.ID?
    ) -> SyncRun {
        let task = Task(priority: .utility) { [weak self] in
            let accounts = try await accountsProvider()
            try Task.checkCancellation()
            await self?.startListeners(accounts)
            for account in accounts {
                try Task.checkCancellation()
                guard await self?.shouldSync(accountID: account.id, targetAccountID: targetAccountID) == true else {
                    continue
                }
                do {
                    try await sync(account)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Account-isolated: one account's failure doesn't stop the
                    // rest of this pass; the loop retries on the next tick.
                    if !(error is CancellationError) {
                        ZenLog.sync.error("account sync failed for \(account.email, privacy: .private(mask: .hash)): \(String(describing: type(of: error)), privacy: .public)")
                    }
                }
            }
        }
        nextRunID &+= 1
        let runID = nextRunID
        let run = SyncRun(id: runID, target: targetAccountID, task: task)
        currentRun = run
        return run
    }

    private func waitForRun(_ run: SyncRun) async throws {
        defer {
            if currentRun?.id == run.id {
                currentRun = nil
            }
        }
        try await run.task.value
    }

    private func shouldSync(accountID: Account.ID, targetAccountID: Account.ID?) -> Bool {
        guard online, !sleeping, !pausedAccountIDs.contains(accountID) else { return false }
        return targetAccountID == nil || targetAccountID == accountID
    }

    func stop() {
        cancelListeners()
        idle = nil
        loopTask?.cancel()
        loopTask = nil
        currentRun?.task.cancel()
        currentRun = nil
        accountsProvider = nil
        sync = nil
    }

    private func runLoop() async {
        while !Task.isCancelled {
            do {
                let cadence = SyncCadence.resolve(
                    isFocused: isFocused(),
                    isVisible: isVisible(),
                    isEnergyConstrained: isEnergyConstrained(),
                    focusedInterval: focusedInterval,
                    backgroundInterval: backgroundInterval,
                    constrainedFocusedInterval: constrainedFocusedInterval,
                    constrainedBackgroundInterval: constrainedBackgroundInterval,
                    focusedTolerance: focusedTolerance,
                    backgroundTolerance: backgroundTolerance,
                    constrainedFocusedTolerance: constrainedFocusedTolerance,
                    constrainedBackgroundTolerance: constrainedBackgroundTolerance
                )
                try await timer.sleep(for: cadence.interval, tolerance: cadence.tolerance)
                try await triggerNow()
            } catch {
                if !(error is CancellationError) {
                    ZenLog.sync.error("scheduled sync pass failed: \(String(describing: type(of: error)), privacy: .public)")
                }
                continue
            }
        }
    }
}
