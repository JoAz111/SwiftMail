// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func enqueueDraftOperation<Result: Sendable>(
        key: DraftOperationKey,
        operation: @escaping @MainActor () async -> Result
    ) -> Task<Result, Never> {
        let predecessor = draftOperationTails[key]?.completion
        nextDraftOperationToken &+= 1
        let token = nextDraftOperationToken
        let task = Task { @MainActor [weak self] in
            _ = await predecessor?.value
            let result = await operation()
            if self?.draftOperationTails[key]?.token == token {
                self?.draftOperationTails.removeValue(forKey: key)
            }
            return result
        }
        let completion = Task { @MainActor in
            _ = await task.value
        }
        draftOperationTails[key] = DraftOperationTail(token: token, completion: completion)
        return task
    }

    @MainActor
    func execute<Input: Encodable & Sendable>(
        id: String,
        input: Input,
        accountID: String,
        requestID: UUID,
        scope: MailOperationScope
    ) async -> MailOperationEnvelope {
        let context = MailOperationContext(
            accountID: accountID,
            requestID: requestID,
            actor: .user,
            grantedScope: scope
        )
        do {
            let envelope = await operations.execute(
                id: id,
                input: try JSONEncoder().encode(input),
                context: context
            )
            if syncStatus == .offline, Self.queuedMailboxOperationIDs.contains(id) {
                await refreshQueuedActionCount()
            }
            return envelope
        } catch {
            return MailOperationEnvelope(
                operationID: id,
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "encodingFailed",
                    field: "input"
                ))
            )
        }
    }

    private static let queuedMailboxOperationIDs: Set<String> = [
        "archiveThread",
        "snoozeThread",
        "markRead",
        "markUnread",
        "trashThread",
        "untrashThread",
        "markSpam",
        "unmarkSpam",
        "starThread",
        "unstarThread",
        "applyLabel",
        "removeLabel",
    ]

    static func mailThread(from value: MailOperationThread) -> MailThread {
        let date = value.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return MailThread(
            id: value.id,
            sender: value.sender,
            senderEmail: value.senderEmail,
            subject: value.subject,
            snippet: value.snippet,
            dateLabel: "",
            categories: [],
            avatarText: String(value.sender.prefix(1)).uppercased(),
            isUnread: value.isUnread,
            isStarred: value.isStarred,
            bodyPreview: value.snippet,
            bodyHTML: "",
            date: date,
            messageCount: value.messageCount,
            participantNames: value.participantNames,
            attachmentNames: value.attachmentNames,
            labelIDs: value.labelIDs
        )
    }

    // MARK: Zen mode
}
