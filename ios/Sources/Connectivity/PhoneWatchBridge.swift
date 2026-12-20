import Foundation
import OSLog
import WatchConnectivity
import ZenMailCore

/// Keeps Apple Watch on the latest bounded mailbox projection and accepts
/// reliable, idempotent actions from the Watch.
final class PhoneWatchBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let session: WCSession?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let lock = NSLock()

    private var isSessionActivated = false
    private let inbox = DispatchQueue(label: "app.zenmail.watch.inbox", qos: .utility)
    private var operationHandler: (@Sendable (MailOperation) -> Void)?
    private var latestApplicationContext: [String: Any]?

    override init() {
        session = WCSession.isSupported() ? .default : nil
        super.init()

        if let session {
            session.delegate = self
            isSessionActivated = session.activationState == .activated

            if !isSessionActivated {
                session.activate()
            }
        }
    }

    @MainActor
    func connect(to mailbox: MailboxStore) {
        #if DEBUG
        if mailbox.accountID == .preview,
           !ProcessInfo.processInfo.arguments.contains(
               "-ZenMailEnableWatchActions"
           )
        {
            inbox.async { self.operationHandler = nil }
            publish(mailbox)
            return
        }
        #endif

        let handler: @Sendable (MailOperation) -> Void = {
            [weak mailbox, weak self] operation in
            Task { @MainActor in
                guard let self, let mailbox, mailbox.accountID == operation.accountID else { return }
                // Only a fresh phone snapshot can validate the reviewed message.
                if let task = mailbox.accept(operation) {
                    await task.value
                    self.publish(mailbox)
                }
                if operation.accountID != .preview {
                    self.inbox.async {
                        _ = self.updateInbox { $0.removeAll { $0.id == operation.id } }
                    }
                }
            }
        }

        inbox.async {
            self.operationHandler = handler
            for operation in self.updateInbox() { handler(operation) }
        }
        publish(mailbox)
    }

    @MainActor
    func publish(_ mailbox: MailboxStore) {
        let payload = WatchMailboxSnapshotPayload(
            accountID: mailbox.accountID,
            revision: mailbox.revision,
            generatedAt: .now,
            totalInboxCount: mailbox.inboxCount,
            priorityThreads: mailbox.priorityThreads.map(
                WatchThreadSummary.init
            )
        )

        guard let data = try? encoder.encode(payload) else {
            return
        }

        let context: [String: Any] = [
            WatchTransferKey.snapshot: data,
        ]

        let shouldPublish = lock.withLock {
            latestApplicationContext = context
            return isSessionActivated
        }

        if shouldPublish {
            try? session?.updateApplicationContext(context)
        }
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        let context = lock.withLock {
            isSessionActivated =
                activationState == .activated && error == nil
            return isSessionActivated ? latestApplicationContext : nil
        }
        if let context {
            try? session.updateApplicationContext(context)
        }
    }

    func session(
        _ session: WCSession,
        didReceiveUserInfo userInfo: [String: Any] = [:]
    ) {
        guard let data = userInfo[WatchTransferKey.action] as? Data,
              let payload = try? decoder.decode(
                  WatchMailActionPayload.self,
                  from: data
              ),
              payload.operation.hasConsistentAccountScope
        else {
            return
        }

        switch payload.operation.action {
        case .done, .reply: break
        default: return
        }
        // WatchConnectivity calls its delegate on a background thread. Persist
        // before returning, even when the phone has yet to finish sign-in.
        inbox.sync {
            let operation = payload.operation
            if operation.accountID == .preview {
                operationHandler?(operation)
                return
            }
            var inserted = false
            let saved = updateInbox { pending in
                guard !pending.contains(where: { $0.id == operation.id }) else { return }
                pending.append(operation)
                inserted = true
            }
            if inserted && !saved.isEmpty { operationHandler?(operation) }
        }
    }

    private func updateInbox(_ change: (inout [MailOperation]) -> Void = { _ in }) -> [MailOperation] {
        dispatchPrecondition(condition: .onQueue(inbox))
        do {
            let folder = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let file = folder.appendingPathComponent("watch-inbox-v2.json")
            let previous: [MailOperation]
            do { previous = try JSONDecoder().decode([MailOperation].self, from: Data(contentsOf: file)) }
            catch CocoaError.fileReadNoSuchFile { previous = [] }
            var pending = previous
            change(&pending)
            if pending != previous {
                guard pending.count <= 64 else { throw CocoaError(.fileWriteOutOfSpace) }
                try JSONEncoder().encode(pending).write(to: file,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            return pending
        } catch {
            Logger(subsystem: "app.zenmail", category: "Watch").error("Watch inbox unavailable")
            return []
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {
        lock.withLock {
            isSessionActivated = false
        }
    }

    func sessionDidDeactivate(_ session: WCSession) {
        lock.withLock {
            isSessionActivated = false
        }
        session.activate()
    }
}

private enum WatchTransferKey {
    static let snapshot = "app.zenmail.watch.snapshot.v1"
    static let action = "app.zenmail.watch.action.v1"
}
