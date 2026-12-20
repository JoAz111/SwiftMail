import Foundation
import Observation
import WatchConnectivity
import ZenMailCore

final class WatchMailboxService: NSObject, MailboxServing, WCSessionDelegate,
    @unchecked Sendable
{
    private let session: WCSession?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let lock = NSLock()

    private var latestPayload: WatchMailboxSnapshotPayload?
    private var updateContinuations: [
        UUID: AsyncStream<MailboxSnapshot>.Continuation
    ] = [:]

    override init() {
        #if DEBUG
        latestPayload = WatchMailboxSnapshotPayload(
            snapshot: PreviewMailboxFixtures.inboxSnapshot
        )
        #endif

        session = WCSession.isSupported() ? .default : nil
        super.init()

        if let session {
            session.delegate = self
            receiveApplicationContext(session.receivedApplicationContext)

            if session.activationState != .activated {
                session.activate()
            }
        }
    }

    func fetchInbox() async throws -> MailboxSnapshot {
        guard let snapshot = currentSnapshot else {
            throw WatchMailboxServiceError.waitingForPhone
        }
        return snapshot
    }

    func perform(_ operation: MailOperation) async throws {
        guard let session, session.activationState == .activated else {
            throw WatchMailboxServiceError.connectivityUnavailable
        }

        let payload = WatchMailActionPayload(operation: operation)
        let data = try encoder.encode(payload)
        let userInfo: [String: Any] = [
            WatchTransferKey.action: data,
        ]
        _ = session.transferUserInfo(userInfo)
    }

    var currentSnapshot: MailboxSnapshot? {
        lock.withLock {
            latestPayload.map(Self.snapshot(from:))
        }
    }

    func snapshots() -> AsyncStream<MailboxSnapshot> {
        AsyncStream { continuation in
            let id = UUID()
            let current = lock.withLock { () -> MailboxSnapshot? in
                updateContinuations[id] = continuation
                return latestPayload.map(Self.snapshot(from:))
            }

            if let current {
                continuation.yield(current)
            }

            continuation.onTermination = { [weak self] _ in
                _ = self?.lock.withLock {
                    self?.updateContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        guard activationState == .activated, error == nil else { return }
        receiveApplicationContext(session.receivedApplicationContext)
    }

    func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        receiveApplicationContext(applicationContext)
    }

    private func receiveApplicationContext(
        _ applicationContext: [String: Any]
    ) {
        guard let data = applicationContext[WatchTransferKey.snapshot] as? Data,
              let payload = try? decoder.decode(
                  WatchMailboxSnapshotPayload.self,
                  from: data
              ),
              payload.hasConsistentAccountScope
        else {
            return
        }

        let snapshot = Self.snapshot(from: payload)
        let continuations = lock.withLock {
            latestPayload = payload
            return Array(updateContinuations.values)
        }
        continuations.forEach { $0.yield(snapshot) }
    }

    private static func snapshot(
        from payload: WatchMailboxSnapshotPayload
    ) -> MailboxSnapshot {
        MailboxSnapshot(
            accountID: payload.accountID,
            inboxThreads: payload.priorityThreads.map(\.companionThread),
            fetchedAt: payload.generatedAt,
            revision: payload.revision,
            totalCount: payload.totalInboxCount
        )
    }
}

@MainActor
@Observable
final class WatchAppModel {
    private(set) var mailbox: MailboxStore?

    @ObservationIgnored
    private let service: WatchMailboxService

    init(service: WatchMailboxService = WatchMailboxService()) {
        self.service = service

        if let snapshot = service.currentSnapshot {
            mailbox = MailboxStore(
                service: service,
                initialSnapshot: snapshot
            )
        }
    }

    func listen() async {
        for await snapshot in service.snapshots() {
            if mailbox?.accountID == snapshot.accountID {
                await mailbox?.refresh()
            } else {
                mailbox = MailboxStore(
                    service: service,
                    initialSnapshot: snapshot
                )
            }
        }
    }
}

private enum WatchMailboxServiceError: LocalizedError {
    case waitingForPhone
    case connectivityUnavailable

    var errorDescription: String? {
        switch self {
        case .waitingForPhone:
            "Open ZenMail on your iPhone to load urgent mail."
        case .connectivityUnavailable:
            "Apple Watch connectivity is unavailable."
        }
    }
}

private enum WatchTransferKey {
    static let snapshot = "app.zenmail.watch.snapshot.v1"
    static let action = "app.zenmail.watch.action.v1"
}
