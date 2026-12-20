// SPDX-License-Identifier: MIT
//
// Process-local mailbox state for the debug preview engine. It lets the real
// compose and reply UI complete sends without touching Gmail or user data.

#if DEBUG
import Foundation

final class PreviewEngineEventBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [@Sendable (EngineEvent) -> Void] = []

    func observe(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        lock.lock()
        observers.append(observer)
        lock.unlock()
    }

    func emit(_ event: EngineEvent) {
        lock.lock()
        let callbacks = observers
        lock.unlock()
        callbacks.forEach { $0(event) }
    }
}

actor PreviewMailState {
    static let accountID = "preview"
    static let accountEmail = "demo@swiftmail.example"

    struct PendingSend {
        let email: OutgoingEmail
        let task: Task<Void, Never>
    }

    struct StagedAttachmentKey: Hashable {
        let draftID: String
        let attachmentID: String
    }

    struct DeliveredAttachmentKey: Hashable {
        let messageID: String
        let attachmentID: String
    }

    nonisolated let events = PreviewEngineEventBroadcaster()

    var sendCounter = 0
    private var actionCounter = 0
    var attachmentCounter = 0
    var threadOverrides: [MailThread.ID: MailThread] = [:]
    var messagesByThreadID: [MailThread.ID: [MailMessage]] = [:]
    var sentThreadIDs: [MailThread.ID] = []
    private var archivedThreadIDs = Set<MailThread.ID>()
    var pendingSends: [String: PendingSend] = [:]
    var stagedAttachmentData: [StagedAttachmentKey: Data] = [:]
    var attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:]
    var deliveredAttachmentData: [DeliveredAttachmentKey: Data] = [:]
    private var userLabels: [GmailLabel] = PreviewData.userLabels

    nonisolated func observeEvents(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        events.observe(observer)
    }

    func threads(in mailbox: Mailbox) -> [MailThread] {
        let base = PreviewData.threads(for: mailbox)
            .filter { mailbox != .inbox || !archivedThreadIDs.contains($0.id) }
            .map { threadOverrides[$0.id] ?? $0 }
            .sorted { lhs, rhs in
                let lhsDate = lhs.date ?? .distantPast
                let rhsDate = rhs.date ?? .distantPast
                return lhsDate == rhsDate ? lhs.id < rhs.id : lhsDate > rhsDate
            }
        guard mailbox == .sent else { return base }

        let sent = sentThreadIDs.reversed().compactMap { threadOverrides[$0] }
        let sentIDs = Set(sent.map(\.id))
        return sent + base.filter { !sentIDs.contains($0.id) }
    }

    func archive(threadID: MailThread.ID, accountID: String) throws {
        try requirePreviewAccount(accountID)
        guard var thread = thread(id: threadID) else {
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
        thread.labelIDs.removeAll { $0 == "INBOX" }
        threadOverrides[threadID] = thread
        archivedThreadIDs.insert(threadID)
    }

    func thread(id: MailThread.ID) -> MailThread? {
        threadOverrides[id] ?? PreviewData.thread(id: id)
    }

    func messages(threadID: MailThread.ID) -> [MailMessage] {
        messagesByThreadID[threadID] ?? PreviewData.messages(for: threadID)
    }

    func labels(accountID: String) throws -> [GmailLabel] {
        try requirePreviewAccount(accountID)
        return userLabels
    }

    func createLabel(
        name: String,
        backgroundColor: String,
        accountID: String
    ) throws -> GmailLabel {
        try requirePreviewAccount(accountID)
        actionCounter += 1
        let label = GmailLabel(
            id: "Label_Preview_\(actionCounter)",
            name: name,
            colorHex: backgroundColor,
            unreadThreadCount: 0
        )
        userLabels.append(label)
        return label
    }

    func updateLabelColor(
        id: GmailLabel.ID,
        backgroundColor: String,
        accountID: String
    ) throws -> GmailLabel {
        try requirePreviewAccount(accountID)
        guard let index = userLabels.firstIndex(where: { $0.id == id }) else {
            throw SwiftMailExplicitOperationError.unsupported
        }
        let current = userLabels[index]
        let updated = GmailLabel(
            id: current.id,
            name: current.name,
            colorHex: backgroundColor,
            unreadThreadCount: current.unreadThreadCount
        )
        userLabels[index] = updated
        return updated
    }

    func deleteLabel(id: GmailLabel.ID, accountID: String) throws {
        try requirePreviewAccount(accountID)
        guard userLabels.contains(where: { $0.id == id }) else {
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
        userLabels.removeAll { $0.id == id }
        for threadID in Array(threadOverrides.keys) {
            threadOverrides[threadID]?.labelIDs.removeAll { $0 == id }
        }
    }

    func setLabel(
        _ labelID: GmailLabel.ID,
        applied: Bool,
        threadID: MailThread.ID,
        accountID: String
    ) throws {
        try requirePreviewAccount(accountID)
        guard var thread = threadOverrides[threadID] ?? PreviewData.thread(id: threadID) else {
            throw SwiftMailExplicitOperationError.unsupported
        }
        var labels = Set(thread.labelIDs)
        if applied {
            labels.insert(labelID)
        } else {
            labels.remove(labelID)
        }
        thread.labelIDs = labels.sorted()
        threadOverrides[threadID] = thread
        events.emit(EngineEvent(
            kind: .emailUpdated,
            accountID: Self.accountID,
            threadID: threadID,
            newCount: nil,
            sourceActionID: nil
        ))
    }

    func send(_ email: OutgoingEmail, accountID: String) throws -> SentMessageResult {
        try requirePreviewAccount(accountID)
        return try commit(email, sourceActionID: nil)
    }

    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String
    ) throws -> PendingSendReceipt {
        try requirePreviewAccount(accountID)
        _ = try validatedAttachmentData(for: email)
        actionCounter += 1
        let actionID = "preview-send-action-\(actionCounter)"
        let delay = executeAfter.timeIntervalSinceNow
        guard delay > 0 else {
            _ = try commit(email, sourceActionID: actionID)
            return PendingSendReceipt(actionID: actionID, executeAfter: executeAfter, pending: false)
        }

        let nanoseconds = UInt64(delay * 1_000_000_000)
        let task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            await self?.commitPendingSend(actionID: actionID)
        }
        pendingSends[actionID] = PendingSend(email: email, task: task)
        return PendingSendReceipt(actionID: actionID, executeAfter: executeAfter, pending: true)
    }

    func cancelScheduledSend(actionID: String, accountID: String) throws -> OutgoingEmail? {
        try requirePreviewAccount(accountID)
        guard let pending = pendingSends.removeValue(forKey: actionID) else { return nil }
        pending.task.cancel()
        return pending.email
    }
}
#endif
