// SPDX-License-Identifier: MIT

import Foundation

actor NativeSyncScheduler {
    var mail = MailJobs()
    private var generation: UInt64 = 0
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
    private var pausedAccountIDs: Set<Account.ID> = []
    private var accountsProvider: (@Sendable () async throws -> [Account])?
    private var sync: (@Sendable (Account) async throws -> Void)?
    private var idle: GmailIdle?
    private var listeners: [Account.ID: (generation: UUID, task: Task<Void, Never>)] = [:]
    var calendarJobs = CalendarJobs()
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
        calendar: CalendarJobs.Work? = nil,
        sync: @escaping @Sendable (Account) async throws -> Void
    ) async {
        stop()
        self.accountsProvider = accountsProvider
        self.sync = sync
        self.idle = idle
        calendarJobs.work = calendar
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
            AppLog.sync.error("initial sync pass failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    func triggerNow() async throws {
        guard let accountsProvider, let sync else { return }
        try await triggerNow(accountsProvider: accountsProvider, sync: sync)
    }

    func triggerNow(
        accountsProvider: @escaping @Sendable () async throws -> [Account],
        sync: @escaping @Sendable (Account) async throws -> Void
    ) async throws {
        let accounts = try await loadAccounts(accountsProvider)
        scheduleMail(accounts, targets: nil, catchUp: false, sync: sync)
        for account in accounts { await waitForMail(account.id) }
    }

    private func loadAccounts(_ provider: @Sendable () async throws -> [Account]) async throws -> [Account] {
        let ticket = generation
        let accounts = try await provider()
        try Task.checkCancellation()
        guard generation == ticket else { throw CancellationError() }
        startListeners(accounts)
        return accounts
    }

    func pause(accountID: Account.ID) async throws {
        pauseFromCurrentRun(accountID: accountID)
        await waitForMail(accountID)
    }

    /// A reauthentication failure occurs inside the very job we must fence.
    func pauseFromCurrentRun(accountID: Account.ID) {
        generation &+= 1
        pausedAccountIDs.insert(accountID)
        discardQueuedMail(accountID)
        cancelCalendar(accountID)
        mail.retry[accountID] = nil
        invalidateListener(accountID)
    }

    func resumeAndTrigger(accountID: Account.ID) async throws {
        guard let accountsProvider, let sync else { return }
        let ticket = generation
        await waitForMail(accountID)
        guard ticket == generation else { throw CancellationError() }
        let accounts = try await loadAccounts(accountsProvider)
        pausedAccountIDs.remove(accountID)
        invalidateListener(accountID)
        startListeners(accounts)
        scheduleMail(accounts, targets: [accountID], catchUp: true, sync: sync)
        await waitForMail(accountID)
    }

    func isPaused(accountID: Account.ID) -> Bool {
        pausedAccountIDs.contains(accountID)
    }

    /// Discards lifecycle quarantine without starting a targeted run.
    func clearPause(accountID: Account.ID) {
        pausedAccountIDs.remove(accountID)
    }

    func accountChanged(_ id: Account.ID) {
        generation &+= 1
        discardQueuedMail(id)
        mail.retry[id] = nil
        cancelCalendar(id)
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
        else {
            stopMail(cancelRunning: false)
            cancelListeners()
            cancelCalendars()
        }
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
        guard online, !sleeping, !Task.isCancelled else { return }
        pollCalendars(accounts.map(\.id), constrained: isEnergyConstrained() || !isFocused())
        guard let idle else { return }
        let ids = Set(accounts.map(\.id))
        for id in listeners.keys where !ids.contains(id) { invalidateListener(id) }
        for account in accounts where !account.isMicrosoft && listeners[account.id] == nil && !pausedAccountIDs.contains(account.id) {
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
        if let job = mail.jobs[id] {
            // A queued read covers this hint. An active read may have
            // already passed the change, so retain one trailing read.
            if job.task != nil { mail.jobs[id]?.catchUp = true }
            return
        }
        enqueue(id)
    }

    /// Remove a hint only when installing its pass. A hint received while
    /// history.list is in flight must survive for a subsequent cursor read.
    func enqueue(_ id: Account.ID?) {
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
            guard let accountsProvider, let sync, online, !sleeping else { return }
            do {
                let accounts = try await loadAccounts(accountsProvider)
                let targets = catchUpAll ? nil : pending
                pending.removeAll()
                catchUpAll = false
                scheduleMail(accounts, targets: targets, catchUp: true, sync: sync)
            } catch is CancellationError {
                if Task.isCancelled { return }
            } catch {
                AppLog.sync.error("Account lookup failed. Scheduled sync will retry.")
                return
            }
        }
    }

    func shouldSync(accountID: Account.ID) -> Bool {
        online && !sleeping && !pausedAccountIDs.contains(accountID)
    }

    func stop() {
        cancelCalendars()
        calendarJobs = CalendarJobs()
        generation &+= 1
        stopMail(cancelRunning: true)
        mail.retry.removeAll()
        cancelListeners()
        idle = nil
        loopTask?.cancel()
        loopTask = nil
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
                guard let accountsProvider, let sync else { return }
                let accounts = try await loadAccounts(accountsProvider)
                scheduleMail(accounts, targets: nil, catchUp: false, sync: sync)
            } catch {
                if !(error is CancellationError) {
                    AppLog.sync.error("scheduled sync pass failed: \(String(describing: type(of: error)), privacy: .public)")
                }
                continue
            }
        }
    }
}
