// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func refreshCalendar(_ id: String, interval: DateInterval?, discover: Bool) async throws -> CalendarJobs.Report {
        let account = try explicitAccount(id: id)
        return try await withAccountWork(account) {
            let local = CalendarStorage(db: persistence)
            let access = try await oauthClient.access(for: account.email)
            guard access.calendarEnabled && access.isMicrosoft == account.isMicrosoft else {
                let cached = try await local.snapshot([id], during: nil)
                for var edit in cached.edits where edit.failure == nil {
                    edit.failure = ScheduleError.disconnected.localizedDescription
                    try await local.update(edit)
                }
                if !cached.sources.isEmpty { try await local.replaceSources([], account: id) }
                try? await CalendarAlerts.reconcile(id, storage: nil)
                throw ScheduleError.disconnected
            }
            let client: any CalendarRemote
            if account.isMicrosoft {
                client = MicrosoftGraph(account: account, oauth: oauthClient)
            } else {
                client = GoogleCalendarClient(accountID: id, transport: URLSessionGmailHTTPTransport()) {
                    [oauthClient] force in
                    try await oauthClient.calendarBearer(email: account.email, forceRefresh: force)
                }
            }
            let job = CalendarJob(storage: local, remote: client, now: Date())
            let result = try await job.run(account: id, visible: interval, discover: discover)
            try? await CalendarAlerts.reconcile(id, storage: local)
            return result
        }
    }

    func scheduleSnapshot(accounts: [String], during interval: DateInterval) async throws -> ScheduleSnapshot {
        var snapshot = try await CalendarStorage(db: persistence).snapshot(accounts, during: interval)
        for (id, report) in await syncScheduler.calendarReports() where accounts.contains(id) {
            if report.disconnected { snapshot.disconnected.insert(id) }
            snapshot.errors[id] = report.error
        }
        return snapshot
    }

    func requestSchedule(accounts: [String], during interval: DateInterval?, force: Bool) async {
        await syncScheduler.requestCalendar(accounts, interval: interval, force: force)
    }

    func changeEvent(_ change: ScheduleChange) async throws {
        let account = try explicitAccount(id: change.source.accountID)
        try await withAccountWork(account) {
            try await CalendarStorage(db: persistence).enqueue(change)
            await syncScheduler.enqueueCalendar(account.id, discover: false)
        }
    }

    func discardScheduleEdit(_ edit: ScheduleEdit) async throws {
        let account = try explicitAccount(id: edit.change.source.accountID)
        try await withAccountWork(account) {
            try await CalendarStorage(db: persistence).update(edit, discard: true)
        }
    }
}
