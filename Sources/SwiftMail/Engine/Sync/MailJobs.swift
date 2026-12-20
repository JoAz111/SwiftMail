// SPDX-License-Identifier: MIT

import Foundation

/// One slot per account. A poll joins its run. A push during a run
/// requests one more read even if several push signals arrive together.
struct MailJobs {
    typealias Work = @Sendable (Account) async throws -> Void

    struct Job {
        let account: Account
        let work: Work
        var task: Task<Void, Never>?
        var catchUp = false
        var waiters = [CheckedContinuation<Void, Never>]()
    }

    var jobs = [String: Job]()
    var queue = [String]()
    var active = 0
    var retry = [String: SyncRetry]()
}

extension NativeSyncScheduler {
    func scheduleMail(_ accounts: [Account], targets: Set<String>?, catchUp: Bool,
                      sync: @escaping MailJobs.Work) {
        for account in accounts {
            let id = account.id
            guard targets?.contains(id) != false, shouldSync(accountID: id),
                  (mail.retry[id]?.due ?? .distantPast) <= Date() else { continue }
            if let job = mail.jobs[id] {
                if job.task?.isCancelled == true || (job.task != nil && catchUp) { mail.jobs[id]?.catchUp = true }
                continue
            }
            mail.jobs[id] = MailJobs.Job(account: account, work: sync)
            mail.queue.append(id)
        }
        startMailWork()
    }

    private func startMailWork() {
        while mail.active < 3, let id = mail.queue.first {
            mail.queue.removeFirst()
            guard let job = mail.jobs[id] else { continue }
            precondition(job.task == nil)
            mail.active += 1
            mail.jobs[id]?.task = Task(priority: .utility) { [weak self] in
                var retry: SyncRetryReason?
                do {
                    try Task.checkCancellation()
                    try await job.work(job.account)
                } catch {
                    if !Task.isCancelled {
                        retry = SyncRetry.transient(error)
                        AppLog.sync.error("Mail refresh failed. Scheduled sync will retry.")
                    }
                }
                await self?.finishMail(id, retry: retry)
            }
        }
    }

    private func finishMail(_ id: String, retry: SyncRetryReason?) {
        guard let job = mail.jobs.removeValue(forKey: id) else { return }
        precondition(mail.active > 0)
        mail.active -= 1
        if let retry, shouldSync(accountID: id) {
            mail.retry[id, default: SyncRetry()].postpone(until: retry.deadline)
        } else {
            mail.retry[id] = nil
        }
        for waiter in job.waiters { waiter.resume() }
        startMailWork()
        if job.catchUp { enqueue(id) }
    }

    func waitForMail(_ id: String) async {
        guard mail.jobs[id] != nil else { return }
        await withCheckedContinuation { mail.jobs[id]?.waiters.append($0) }
    }

    func discardQueuedMail(_ id: String) {
        mail.jobs[id]?.catchUp = false
        guard mail.jobs[id]?.task == nil else { return }
        mail.queue.removeAll { $0 == id }
        for waiter in mail.jobs.removeValue(forKey: id)?.waiters ?? [] { waiter.resume() }
    }

    func stopMail(cancelRunning: Bool) {
        for id in Array(mail.jobs.keys) {
            discardQueuedMail(id)
            if cancelRunning { mail.jobs[id]?.task?.cancel() }
        }
    }
}
