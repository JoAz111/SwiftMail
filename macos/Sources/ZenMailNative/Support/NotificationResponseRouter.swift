// SPDX-License-Identifier: MIT
//
// This file provides shared Notification Response Router helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

struct NotificationPayload: Equatable, Sendable {
    let accountID: Account.ID
    let threadID: MailThread.ID
    let requestID: UUID

    private static let identifierByteLimit = 1_024

    static func parse(
        _ userInfo: [AnyHashable: Any],
        knownAccountIDs: Set<Account.ID>
    ) -> NotificationPayload? {
        guard let accountID = userInfo["accountID"] as? String,
              knownAccountIDs.contains(accountID),
              !accountID.isEmpty,
              accountID.utf8.count <= identifierByteLimit,
              let threadID = userInfo["threadID"] as? String,
              !threadID.isEmpty,
              threadID.utf8.count <= identifierByteLimit,
              let requestIDString = userInfo["requestID"] as? String,
              let requestID = UUID(uuidString: requestIDString)
        else { return nil }
        return NotificationPayload(
            accountID: accountID,
            threadID: threadID,
            requestID: requestID
        )
    }

    var userInfo: [AnyHashable: Any] {
        [
            "accountID": accountID,
            "threadID": threadID,
            "requestID": requestID.uuidString,
        ]
    }
}

enum NotificationResponseAction: Equatable, Sendable {
    case open
    case archive
    case markRead
    case dismiss
    case unknown
}

enum NotificationRouteResult: Equatable, Sendable {
    case opened
    case executed(MailOperationEnvelope)
    case ignored
}

/// Applies notification responses through the same stable operation boundary
/// as the native UI. The request UUID is created when the notification is
/// posted, so repeated delivery reaches the executor's persisted receipt.
actor NotificationResponseRouter {
    typealias OpenThread = @MainActor @Sendable (Account.ID, MailThread.ID) async -> Void

    private let executor: any MailOperationExecuting
    private let openThread: OpenThread

    init(
        executor: any MailOperationExecuting,
        openThread: @escaping OpenThread = { _, _ in }
    ) {
        self.executor = executor
        self.openThread = openThread
    }

    func handle(
        _ action: NotificationResponseAction,
        userInfo: [AnyHashable: Any],
        knownAccountIDs: Set<Account.ID>
    ) async -> NotificationRouteResult {
        guard let payload = NotificationPayload.parse(
            userInfo,
            knownAccountIDs: knownAccountIDs
        ) else { return .ignored }

        switch action {
        case .open:
            await openThread(payload.accountID, payload.threadID)
            return .opened
        case .archive, .markRead:
            let operationID = action == .archive ? "archiveThread" : "markRead"
            guard let input = try? JSONEncoder().encode(ThreadOperationInput(
                schemaVersion: 1,
                threadID: payload.threadID
            )) else { return .ignored }
            let envelope = await executor.execute(
                id: operationID,
                input: input,
                context: MailOperationContext(
                    accountID: payload.accountID,
                    requestID: payload.requestID,
                    actor: .notification,
                    grantedScope: .thread(
                        accountID: payload.accountID,
                        threadID: payload.threadID
                    )
                )
            )
            return .executed(envelope)
        case .dismiss, .unknown:
            return .ignored
        }
    }
}
