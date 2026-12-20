// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Test Mail Operation UI Operations. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
@testable import ZenMailNative

actor TestMailOperationUIOperations: MailOperationUIOperating {
    private let engine: any ZenMailEngine

    init(engine: any ZenMailEngine) {
        self.engine = engine
    }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        do {
            try await engine.deleteDraft(id: draftID)
            return envelope(
                id: "deleteDraft",
                requestID: requestID,
                output: .deleteDraft(disposition: .localTombstoned)
            )
        } catch {
            return failure(id: "deleteDraft", requestID: requestID)
        }
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        do {
            let decoder = JSONDecoder()
            switch id {
            case "archiveThread":
                try await engine.archive(
                    threadID: try decoder.decode(ThreadOperationInput.self, from: input).threadID)
                return mailboxEnvelope(id: id, requestID: context.requestID)
            case "markRead":
                try await engine.markRead(
                    threadID: try decoder.decode(ThreadOperationInput.self, from: input).threadID)
                return mailboxEnvelope(id: id, requestID: context.requestID)
            case "markUnread":
                try await engine.markUnread(
                    threadID: try decoder.decode(ThreadOperationInput.self, from: input).threadID)
                return mailboxEnvelope(id: id, requestID: context.requestID)
            case "snoozeThread":
                let value = try decoder.decode(SnoozeThreadInput.self, from: input)
                try await engine.snooze(threadID: value.threadID, until: value.until)
                return mailboxEnvelope(id: id, requestID: context.requestID)
            case "trashThread":
                let value = try decoder.decode(ThreadOperationInput.self, from: input)
                let result = try await engine.trash(
                    threadID: value.threadID,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                return mailboxEnvelope(
                    id: id,
                    requestID: context.requestID,
                    disposition: disposition(for: result)
                )
            case "untrashThread":
                let value = try decoder.decode(ThreadOperationInput.self, from: input)
                let result = try await engine.untrash(
                    threadID: value.threadID,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                return mailboxEnvelope(
                    id: id,
                    requestID: context.requestID,
                    disposition: disposition(for: result)
                )
            case "markSpam":
                let value = try decoder.decode(ThreadOperationInput.self, from: input)
                let result = try await engine.markSpam(
                    threadID: value.threadID,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                return mailboxEnvelope(
                    id: id,
                    requestID: context.requestID,
                    disposition: disposition(for: result)
                )
            case "unmarkSpam":
                let value = try decoder.decode(ThreadOperationInput.self, from: input)
                let result = try await engine.unmarkSpam(
                    threadID: value.threadID,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                return mailboxEnvelope(
                    id: id,
                    requestID: context.requestID,
                    disposition: disposition(for: result)
                )
            case "searchMail":
                let value = try decoder.decode(SearchMailInput.self, from: input)
                let page = try await engine.searchThreads(query: value.query, pageToken: value.pageToken)
                return envelope(
                    id: id,
                    requestID: context.requestID,
                    output: .searchMail(
                        threads: page.threads.map(operationThread(from:)),
                        nextPageToken: page.nextPageToken
                    )
                )
            case "sendMail":
                let value = try decoder.decode(SendMailInput.self, from: input)
                let executeAfter = Date().addingTimeInterval(TimeInterval(value.delaySeconds))
                let receipt = try await engine.scheduleSend(
                    value.email,
                    executeAfter: executeAfter,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                return envelope(
                    id: id,
                    requestID: context.requestID,
                    output: .send(
                        actionID: receipt.actionID,
                        executeAfterMilliseconds: Int64(receipt.executeAfter.timeIntervalSince1970 * 1_000),
                        pending: receipt.pending
                    )
                )
            case "undoSend":
                let value = try decoder.decode(UndoSendInput.self, from: input)
                let email = try await engine.cancelScheduledSend(
                    actionID: value.actionID,
                    accountID: context.accountID
                )
                return envelope(
                    id: id,
                    requestID: context.requestID,
                    output: .undoSend(
                        disposition: email == nil ? .alreadySent : .cancelled,
                        email: email
                    )
                )
            default:
                return failure(id: id, requestID: context.requestID)
            }
        } catch {
            return failure(id: id, requestID: context.requestID)
        }
    }

    private func mailboxEnvelope(
        id: String,
        requestID: UUID,
        disposition: MailOperationMailboxDisposition = .accepted
    ) -> MailOperationEnvelope {
        envelope(id: id, requestID: requestID, output: .mailboxMutation(disposition: disposition))
    }

    private func disposition(for result: NativeMailboxActionResult) -> MailOperationMailboxDisposition {
        switch result {
        case .accepted: .accepted
        case .completed: .completed
        case .alreadyInDesiredState: .alreadyInDesiredState
        }
    }

    private func envelope(
        id: String,
        requestID: UUID,
        output: MailOperationOutput
    ) -> MailOperationEnvelope {
        MailOperationEnvelope(
            operationID: id,
            requestID: requestID,
            outcome: .success(
                outputSchema: MailOperationSchema(name: "\(id).output", version: 1),
                output: output
            )
        )
    }

    private func failure(id: String, requestID: UUID) -> MailOperationEnvelope {
        MailOperationEnvelope(
            operationID: id,
            requestID: requestID,
            outcome: .failure(MailOperationFailure(
                code: .executionFailed,
                reason: "testExecutionFailed",
                field: nil
            ))
        )
    }

    private func operationThread(from thread: MailThread) -> MailOperationThread {
        MailOperationThread(
            id: thread.id,
            sender: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            snippet: thread.snippet,
            timestamp: thread.date.map { Int64($0.timeIntervalSince1970) },
            isUnread: thread.isUnread,
            messageCount: thread.messageCount,
            participantNames: thread.participantNames,
            attachmentNames: thread.attachmentNames
        )
    }
}

func makeTestMailStore(
    engine: any ZenMailEngine,
    reachabilityMonitor: NetworkReachabilityMonitoring = NetworkReachabilityMonitor(),
    reloadDebounce: TimeInterval = 0.25
) -> MailStore {
    MailStore(
        engine: engine,
        operations: TestMailOperationUIOperations(engine: engine),
        visibleAccountID: "test-account",
        reachabilityMonitor: reachabilityMonitor,
        reloadDebounce: reloadDebounce
    )
}
