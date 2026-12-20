// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Sync Scheduler Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeSyncSchedulerTests {
    @Test func startSyncsEveryAccountImmediately() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accounts = [
            Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058"),
            Account(id: "acct-2", email: "two@example.com", displayName: nil, avatarColor: "#505058"),
        ]
        let recorder = SyncCallRecorder()

        await scheduler.start(accountsProvider: { accounts }) { account in
            await recorder.record(account.id)
        }

        #expect(await recorder.calls == ["acct-1", "acct-2"])
        await scheduler.stop()
    }

    @Test func triggerNowCoalescesConcurrentTriggers() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let gate = AsyncGate()
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        async let first: Void = scheduler.triggerNow(accountsProvider: {
            [Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")]
        }) { account in
            await recorder.record(account.id)
            await gate.wait()
        }
        async let second: Void = scheduler.triggerNow(accountsProvider: {
            [Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")]
        }) { account in
            await recorder.record(account.id)
            await gate.wait()
        }
        await Task.yield()
        await gate.open()
        try await first
        try await second

        #expect(await recorder.calls == ["acct-1"])
        await scheduler.stop()
    }

    @Test func configuredIntervalsDriveFutureTicks() async throws {
        let timer = ManualSyncTimer()
        let scheduler = NativeSyncScheduler(focusedInterval: 2, backgroundInterval: 9, isFocused: { false }, timer: timer)

        await scheduler.start(accountsProvider: { [] }) { _ in }
        await timer.waitForIntervalCount(1)

        #expect(await timer.intervals == [9])
        #expect(await timer.tolerances == [45])
        await scheduler.stop()
    }

    @Test func stopCancelsFutureTicks() async throws {
        let timer = ManualSyncTimer()
        let scheduler = NativeSyncScheduler(focusedInterval: 1, backgroundInterval: 1, timer: timer)
        let account = Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")
        let recorder = SyncCallRecorder()

        await scheduler.start(accountsProvider: { [account] }) { account in
            await recorder.record(account.id)
        }
        await scheduler.stop()
        await timer.fireNext()

        #expect(await recorder.calls == ["acct-1"])
    }

    @Test func stopCancelsTheInFlightPassBeforeItCanReachAnotherAccount() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accounts = [
            Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058"),
            Account(id: "acct-2", email: "two@example.com", displayName: nil, avatarColor: "#505058"),
        ]
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        let run = Task {
            try await scheduler.triggerNow(accountsProvider: { accounts }) { account in
                await recorder.record(account.id)
                if account.id == "acct-1" {
                    try await Task.sleep(for: .seconds(30))
                }
            }
        }
        await recorder.waitForCallCount(1)
        await scheduler.stop()

        await #expect(throws: CancellationError.self) {
            try await run.value
        }
        #expect(await recorder.calls == ["acct-1"])
    }

    @Test func testLoopRunsAfterFailedInitialSync() async throws {
        let timer = ManualSyncTimer()
        let scheduler = NativeSyncScheduler(focusedInterval: 1, backgroundInterval: 1, timer: timer)
        let account = Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")
        let recorder = SyncCallRecorder()
        let hasFailedOnce = FlagBox()

        await scheduler.start(accountsProvider: { [account] }) { account in
            if await hasFailedOnce.setTrueIfFalse() == false {
                throw TestSyncError.boom
            }
            await recorder.record(account.id)
        }

        // Advance the fake timer one interval so the loop's second tick fires.
        await timer.waitForIntervalCount(1)
        await timer.fireNext()
        await recorder.waitForCallCount(1)

        #expect(await recorder.calls == ["acct-1"])
        await scheduler.stop()
    }

    @Test func providerFailureKeepsTheSingleLoopAliveForTheNextTick() async throws {
        let timer = ManualSyncTimer()
        let account = Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")
        let provider = FailableAccountProvider(accounts: [account])
        let recorder = SyncCallRecorder()
        let scheduler = NativeSyncScheduler(focusedInterval: 1, backgroundInterval: 1, timer: timer)
        await provider.failNextRequest()

        await scheduler.start(accountsProvider: { try await provider.provide() }) { account in
            await recorder.record(account.id)
        }
        await timer.waitForIntervalCount(1)
        await timer.fireNext()
        await recorder.waitForCallCount(1)
        await timer.waitForIntervalCount(2)

        #expect(await provider.requestCount == 2)
        #expect(await recorder.calls == [account.id])
        // A second loop would install another simultaneous sleep after the
        // retry. One pending interval proves the original loop continued.
        #expect(await timer.intervals == [1, 1])
        await scheduler.stop()
    }

    @Test func testOneFailingAccountDoesNotStarveOthers() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let accountB = Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058")
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        try await scheduler.triggerNow(accountsProvider: { [accountA, accountB] }) { account in
            if account.id == "acct-A" {
                throw TestSyncError.boom
            }
            await recorder.record(account.id)
        }

        #expect(await recorder.calls == ["acct-B"])
        await scheduler.stop()
    }

    @Test func pausingOneAccountDoesNotStarveAnother() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let accountB = Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058")
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        try await scheduler.pause(accountID: accountA.id)
        try await scheduler.triggerNow(accountsProvider: { [accountA, accountB] }) { account in
            await recorder.record(account.id)
        }

        #expect(await recorder.calls == [accountB.id])
        await scheduler.stop()
    }

    @Test func resumingAndTargetingRunsOnlyThatAccount() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let accountB = Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058")
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [accountA, accountB] }) { account in
            await recorder.record(account.id)
        }
        await recorder.clear()

        try await scheduler.pause(accountID: accountA.id)
        try await scheduler.resumeAndTrigger(accountID: accountA.id)

        #expect(await recorder.calls == [accountA.id])
        await scheduler.stop()
    }

    @Test func externalPauseMarksAccountBeforeWaitingForSharedRun() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let gate = AsyncGate()
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        let run = Task {
            try await scheduler.triggerNow(accountsProvider: { [accountA] }) { account in
                await recorder.record(account.id)
                await gate.wait()
            }
        }
        await recorder.waitForCallCount(1)
        let pauseCompleted = FlagBox()
        let pause = Task {
            try await scheduler.pause(accountID: accountA.id)
            _ = await pauseCompleted.setTrueIfFalse()
        }

        let pauseObservationDeadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !(await scheduler.isPaused(accountID: accountA.id)),
              ContinuousClock.now < pauseObservationDeadline {
            await Task.yield()
        }

        #expect(await scheduler.isPaused(accountID: accountA.id))
        #expect(await pauseCompleted.value == false)
        await gate.open()
        try await run.value
        try await pause.value
        #expect(await pauseCompleted.value)
        await scheduler.stop()
    }

    @Test func targetedResumeIsNotLostBehindAnUnrelatedSharedRun() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let accountB = Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058")
        let gate = AsyncGate()
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [accountA, accountB] }) { account in
            await recorder.record(account.id)
        }
        await recorder.clear()
        try await scheduler.pause(accountID: accountA.id)

        let unrelatedRun = Task {
            try await scheduler.triggerNow(accountsProvider: { [accountB] }) { account in
                await recorder.record(account.id)
                await gate.wait()
            }
        }
        await recorder.waitForCallCount(1)
        let targetedResume = Task { try await scheduler.resumeAndTrigger(accountID: accountA.id) }
        await Task.yield()
        await gate.open()
        try await unrelatedRun.value
        try await targetedResume.value

        #expect(await recorder.calls == [accountB.id, accountA.id])
        await scheduler.stop()
    }

    @Test func resumeKeepsAccountPausedUntilItOwnsTheTargetedSlot() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let accountB = Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058")
        let gate = AsyncGate()
        let recorder = SyncCallRecorder()
        let gateEnabled = FlagBox()
        await scheduler.start(accountsProvider: { [accountB, accountA] }) { account in
            await recorder.record(account.id)
            if account.id == accountB.id, await gateEnabled.value {
                await gate.wait()
            }
        }
        await recorder.clear()
        try await scheduler.pause(accountID: accountA.id)
        _ = await gateEnabled.setTrueIfFalse()

        let globalRun = Task { try await scheduler.triggerNow() }
        await recorder.waitForCallCount(1)
        let targetedResume = Task { try await scheduler.resumeAndTrigger(accountID: accountA.id) }
        await Task.yield()
        await gate.open()
        try await globalRun.value
        try await targetedResume.value

        #expect(await recorder.calls == [accountB.id, accountA.id])
        await scheduler.stop()
    }

    @Test func failedTargetedStartRestoresPausedState() async throws {
        let account = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let provider = FailableAccountProvider(accounts: [account])
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        await scheduler.start(accountsProvider: { try await provider.provide() }) { _ in }
        try await scheduler.pause(accountID: account.id)
        await provider.failNextRequest()

        await #expect(throws: TestSyncError.boom) {
            try await scheduler.resumeAndTrigger(accountID: account.id)
        }

        #expect(await scheduler.isPaused(accountID: account.id))
        await scheduler.stop()
    }

    @Test func currentHeartbeatCanPauseItselfWithoutAwaitingItsOwnRun() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let accountA = Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058")
        let accountB = Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058")
        let recorder = SyncCallRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        try await scheduler.triggerNow(accountsProvider: { [accountA, accountB] }) { account in
            await recorder.record(account.id)
            if account.id == accountA.id {
                await scheduler.pauseFromCurrentRun(accountID: account.id)
            }
        }

        #expect(await recorder.calls == [accountA.id, accountB.id])
        #expect(await scheduler.isPaused(accountID: accountA.id))
        await scheduler.stop()
    }

    /// Background sync must not ride the P-cores just because the engine was
    /// started from a user-initiated (main-actor) task: heartbeat passes run
    /// at `.utility` so they never compete with the triage loop.
    @Test func heartbeatPassRunsAtUtilityEvenWhenStartedFromUserInitiatedTask() async throws {
        let timer = ManualSyncTimer()
        let scheduler = NativeSyncScheduler(timer: timer)
        let account = Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")
        let priorities = PriorityRecorder()

        await Task(priority: .userInitiated) {
            await scheduler.start(accountsProvider: { [account] }) { _ in
                await priorities.record(current: Task.currentPriority, base: Task.basePriority)
            }
        }.value
        await timer.waitForIntervalCount(1)
        await timer.fireNext()
        await priorities.waitForCount(2)

        let heartbeat = await priorities.samples[1]
        #expect(heartbeat.current == .utility)
        #expect(heartbeat.base == .utility)
        await scheduler.stop()
    }

    /// A pass the user is waiting on (launch, manual refresh) still finishes
    /// promptly: awaiting the `.utility` pass from a higher-priority task
    /// escalates it rather than inverting priority.
    @Test func userAwaitedPassEscalatesAboveItsUtilityBasePriority() async throws {
        let scheduler = NativeSyncScheduler(timer: ManualSyncTimer())
        let account = Account(id: "acct-1", email: "one@example.com", displayName: nil, avatarColor: "#505058")
        let priorities = PriorityRecorder()
        await scheduler.start(accountsProvider: { [] }) { _ in }

        try await Task(priority: .userInitiated) {
            try await scheduler.triggerNow(accountsProvider: { [account] }) { _ in
                await priorities.record(current: Task.currentPriority, base: Task.basePriority)
            }
        }.value

        let sample = try #require(await priorities.samples.first)
        #expect(sample.base == .utility)
        #expect(sample.current >= .userInitiated)
        await scheduler.stop()
    }
}

private actor PriorityRecorder {
    struct Sample: Sendable {
        let current: TaskPriority
        let base: TaskPriority?
    }

    private(set) var samples: [Sample] = []

    func record(current: TaskPriority, base: TaskPriority?) {
        samples.append(Sample(current: current, base: base))
    }

    func waitForCount(_ count: Int) async {
        while samples.count < count {
            await Task.yield()
        }
    }
}

private enum TestSyncError: Error {
    case boom
}

private actor FlagBox {
    private var flag = false

    var value: Bool { flag }

    /// Returns the previous value, then sets the flag to true.
    func setTrueIfFalse() -> Bool {
        let previous = flag
        flag = true
        return previous
    }
}

private actor SyncCallRecorder {
    private(set) var calls: [String] = []

    func record(_ id: String) {
        calls.append(id)
    }

    func clear() {
        calls.removeAll()
    }

    func waitForCallCount(_ count: Int) async {
        while calls.count < count {
            await Task.yield()
        }
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func open() {
        isOpen = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}

private actor ManualSyncTimer: NativeSyncTimer {
    private(set) var intervals: [TimeInterval] = []
    private(set) var tolerances: [TimeInterval] = []
    private var continuations: [CheckedContinuation<Void, Error>] = []

    func sleep(for interval: TimeInterval) async throws {
        try await sleep(for: interval, tolerance: 0)
    }

    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws {
        intervals.append(interval)
        tolerances.append(tolerance)
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func fireNext() {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
    }

    func waitForIntervalCount(_ count: Int) async {
        while intervals.count < count {
            await Task.yield()
        }
    }
}

private actor FailableAccountProvider {
    let accounts: [Account]
    private var shouldFail = false
    private(set) var requestCount = 0

    init(accounts: [Account]) {
        self.accounts = accounts
    }

    func failNextRequest() {
        shouldFail = true
    }

    func provide() throws -> [Account] {
        requestCount += 1
        if shouldFail {
            shouldFail = false
            throw TestSyncError.boom
        }
        return accounts
    }
}
