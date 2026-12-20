// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import Foundation
import Network
import Synchronization

/// A loopback IMAP peer and synthetic Gmail history drive the real socket,
/// account scheduler, sync engine, SQLite store and notification planner.
final class OfflineIdleJourney: Sendable {
    private let sockets = Mutex<[NWConnection]>([])
    private let progress = Mutex(Progress())
    private let heartbeat = Heartbeat()
    private let access = GoogleMailboxAccess(clientID: "987-idle.apps.googleusercontent.com", idleEnabled: true)
    typealias Failure = OffscreenGoldens.Failure

    /// Advance the regular heartbeat only after the unobserved arrival.
    private struct Heartbeat: NativeSyncTimer {
        let ticks = AsyncStream<Void>.makeStream()
        func sleep(for interval: TimeInterval) async throws {
            for await _ in ticks.stream { return }
            throw CancellationError()
        }
    }

    private struct Progress {
        var first = 0
        var second = 0
        var holding = false
        var release = false
        var alerts: [String] = []
    }

    private static func until(_ message: String, _ condition: () throws -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(6)
        while try !condition() {
            guard ContinuousClock.now < limit else { throw Failure(message) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func run(folder: URL) async throws {
        try await OfflineIdleJourney().exercise(folder: folder)
    }

    private func exercise(folder: URL) async throws {
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: local)
        listener.newConnectionHandler = { [self] incoming in sockets.withLock { $0.append(incoming) } }
        listener.start(queue: DispatchQueue(label: "app.swiftmail.synthetic-imap"))
        defer { listener.cancel() }
        try await Self.until("Loopback IMAP listener did not start") { (listener.port?.rawValue ?? 0) != 0 }
        guard let port = listener.port else { throw Failure("Missing loopback port") }

        let store = OfflineGoogleJourney.Credentials()
        let oauth = OfflineGoogleJourney.makeClient(store)
        let other = GoogleMailboxAccess(clientID: "654-noidle.apps.googleusercontent.com")
        let first = try await oauth.finishOAuth(callbackURL: OfflineGoogleJourney.redirect(oauth, access, "local"))
        let second = try await oauth.finishOAuth(callbackURL: OfflineGoogleJourney.redirect(oauth, other, "regular"))
        let idle = GmailIdle(bearer: { account, force in
            try await oauth.idleBearer(email: account.email, forceRefresh: force)
        }, connect: {
            let socket = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            socket.stateUpdateHandler = { state in
                switch state {
                case .failed(let error), .waiting(let error): print("Synthetic loopback socket error \(error)")
                default: break
                }
            }
            return socket
        }, renewal: .seconds(1), retryFloor: 0.05)

        let db = try MailPersistenceController(storeURL: folder.appendingPathComponent("idle.sqlite"))
        for account in [first, second] {
            try db.upsertAccount(account, makeActive: account.id == first.id)
            try db.markAccountSynced(accountID: account.id, historyID: "20", needsFullSync: false)
        }
        let transport = SampleTransport(folder: folder, interrupt: false)
        let quietMailbox = SampleTransport(folder: folder, interrupt: false)
        await transport.setArrivalReady(false)
        await quietMailbox.setArrivalReady(false)
        let scheduler = NativeSyncScheduler(timer: heartbeat)
        await start(scheduler, db, first, transport, quietMailbox, idle)
        do {
            try await checkDelivery(first, second, db, transport, scheduler)
            try await checkRecovery(first, second, db, quietMailbox, scheduler)
        } catch {
            await scheduler.stop()
            throw error
        }
        await scheduler.stop()
    }

    private func start(
        _ scheduler: NativeSyncScheduler, _ db: MailPersistenceController, _ first: Account,
        _ transport: SampleTransport, _ quietMailbox: SampleTransport, _ idle: GmailIdle
    ) async {
        let sync = NativeMailSyncEngine(persistence: db, serviceFactory: { account in
            account.id == first.id ? transport : quietMailbox
        })
        sync.observeEvents { [self] event in
            if NotificationPlanner.plan(for: event) != nil, let id = event.threadID {
                progress.withLock { $0.alerts.append(id) }
            }
        }
        await scheduler.start(accountsProvider: { try db.accounts() }, idle: idle) { [self] account in
            try await sync.sync(account: account)
            let hold = progress.withLock { value -> Bool in
                if account.id == first.id {
                    value.first += 1
                    value.holding = value.first == 3
                    return value.holding
                }
                value.second += 1
                return false
            }
            if hold {
                try await Self.until("In-flight pass did not release") { progress.withLock { $0.release } }
            }
        }
    }

    private func accept(
        _ first: Account, _ stage: String, reject: Bool = false, localized: Bool = true
    ) async throws -> IMAPChannel {
        try await Self.until("No IMAP connection during \(stage)") { sockets.withLock { !$0.isEmpty } }
        let connection = sockets.withLock { $0.removeFirst() }
        let peer = IMAPChannel(connection)
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            peer.close()
        }
        defer { timeout.cancel() }
        try await peer.write("* OK synthetic")
        guard try await peer.read() == "A1 CAPABILITY" else { throw Failure("Missing capability check") }
        try await peer.write("* CAPABILITY IMAP4rev1 AUTH=XOAUTH2 SASL-IR IDLE")
        try await peer.write("A1 OK ready")
        let token = (reject ? "initial-" : "renewed-") + access.clientID
        let expected = Data("user=\(first.email)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
        guard try await peer.read() == "A2 AUTHENTICATE XOAUTH2 \(expected)" else {
            throw Failure("Wrong IMAP account or token")
        }
        if reject {
            try await peer.write("+ eyJzdGF0dXMiOiI0MDEifQ==")
            guard try await peer.read().isEmpty else { throw Failure("Missing SASL completion") }
            try await peer.write("A2 NO rejected")
            return peer
        }
        try await peer.write("A2 OK authorized")
        guard try await peer.read() == #"A3 LIST "" "*""# else { throw Failure("Missing mailbox discovery") }
        let mailbox = localized ? #""[Gmail]/Tous les messages""# : #""[Gmail]/All Mail""#
        try await peer.write(#"* LIST (\HasNoChildren) "/" "INBOX""#)
        if localized { try await peer.write("* LIST (\\HasNoChildren \\All) \"/\" \(mailbox)") }
        try await peer.write("A3 OK listed")
        guard try await peer.read() == "A4 EXAMINE \(mailbox)" else { throw Failure("Wrong read-only mailbox") }
        try await peer.write("* 4 EXISTS")
        try await peer.write("A4 OK [READ-ONLY] examine")
        guard try await peer.read() == "I1 IDLE" else { throw Failure("No IDLE") }
        try await peer.write("+ idling")
        return peer
    }

    private func checkDelivery(
        _ first: Account, _ second: Account, _ db: MailPersistenceController,
        _ transport: SampleTransport, _ scheduler: NativeSyncScheduler
    ) async throws {
        let rejected = try await accept(first, "initial login", reject: true)
        defer { rejected.close() }
        let peer = try await accept(first, "token renewal")
        defer { peer.close() }
        try await Self.until("Missing initial IMAP catch-up") { progress.withLock { $0.first == 2 } }
        try await peer.write("* 5 EXISTS")
        try await Self.until("EXISTS did not schedule history") { progress.withLock { $0.holding } }
        await transport.setArrivalReady(true)
        for _ in 0..<20 { try await peer.write("* 6 EXISTS") }
        try await peer.write("* 3 EXPUNGE")
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            peer.close()
        }
        defer { timeout.cancel() }
        guard try await peer.read() == "DONE" else { throw Failure("IDLE renewal missing DONE") }
        try await peer.write("* 1 FETCH (FLAGS (\\Seen))")
        try await peer.write("I1 OK idle finished")
        guard try await peer.read() == "I2 IDLE" else { throw Failure("Missing second IDLE") }
        try await peer.write("+ idling")
        progress.withLock { $0.release = true }
        try await Self.until("Change lost during sync") { progress.withLock { $0.first >= 4 } }
        try await Task.sleep(for: .milliseconds(300))
        guard progress.withLock({ $0.first == 4 && $0.second == 1 && $0.alerts == ["c100"] }),
              try db.accountSyncState(accountID: first.id).historyID == "21",
              try db.accountSyncState(accountID: second.id).historyID == "20",
              try db.inboxThreadIDs(accountID: first.id).contains("c100") else {
            throw Failure("IMAP burst duplicated an alert, lost mail or crossed accounts")
        }
        await scheduler.connectivity(sleeping: true)
        await scheduler.connectivity(online: false)
        await scheduler.connectivity(sleeping: false)
        let sleepStart = ContinuousClock.now
        guard (try? await peer.read()) == nil, sleepStart.duration(to: .now) < .seconds(2) else {
            throw Failure("Socket survived sleep")
        }
        try await Task.sleep(for: .milliseconds(240))
        guard sockets.withLock({ $0.isEmpty }) else { throw Failure("Reconnected offline") }
    }

    private func checkRecovery(
        _ first: Account, _ second: Account, _ db: MailPersistenceController,
        _ quietMailbox: SampleTransport, _ scheduler: NativeSyncScheduler
    ) async throws {
        await scheduler.connectivity(online: true)
        let resumed = try await accept(first, "online recovery", localized: false)
        resumed.close()
        let afterDrop = try await accept(first, "dropped socket recovery")
        defer { afterDrop.close() }
        try await scheduler.pause(accountID: first.id)
        let stopTimeout = Task {
            try await Task.sleep(for: .seconds(3))
            afterDrop.close()
        }
        defer { stopTimeout.cancel() }
        let pauseStart = ContinuousClock.now
        guard (try? await afterDrop.read()) == nil, pauseStart.duration(to: .now) < .seconds(2) else {
            throw Failure("Socket survived pause")
        }
        try await Task.sleep(for: .milliseconds(220))
        guard sockets.withLock({ $0.isEmpty }) else { throw Failure("Paused account restarted") }
        guard progress.withLock({ $0.alerts == ["c100"] && $0.second == 2 }),
              try db.accountSyncState(accountID: second.id).historyID == "20" else {
            throw Failure("Reconnect did not reconcile both mailboxes exactly once")
        }
        // The second account opted out. Its new message has no IMAP signal.
        await quietMailbox.setArrivalReady(true)
        heartbeat.ticks.continuation.yield(())
        try await Self.until("Poll missed unobserved mail") { progress.withLock { $0.second == 3 } }
        guard try db.accountSyncState(accountID: second.id).historyID == "21",
              try db.inboxThreadIDs(accountID: second.id).contains("c100"),
              progress.withLock({ $0.alerts == ["c100", "c100"] }),
              sockets.withLock({ $0.isEmpty }) else { throw Failure("Polling fallback failed") }
        print("Loopback IMAP E2E passed. XOAUTH2 retry, localized EXAMINE, DONE, burst during sync, one SQLite arrival and alert plan, sleep, offline, reconnect, drop, pause and polling fallback.")
    }
}
#endif
