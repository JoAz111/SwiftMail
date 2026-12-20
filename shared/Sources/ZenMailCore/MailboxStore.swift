import Foundation
import Observation

@MainActor
@Observable
public final class MailboxStore {
    public let accountID: MailAccountID
    public private(set) var inboxThreads: [CompanionThread]
    public private(set) var inboxCount: Int
    public private(set) var revision: UInt64
    public private(set) var laterThreads: [CompanionThread] = []
    public private(set) var lowAttentionBundle: LowAttentionBundle?
    public private(set) var sentReplyThreadIDs: Set<MailThreadID> = []
    public private(set) var unsubscribedSenderEmails: Set<String> = []
    public private(set) var hasRefreshed = false
    public private(set) var refreshErrorMessage: String?
    public private(set) var actionErrorMessage: String?

    @ObservationIgnored
    private let service: any MailboxServing

    @ObservationIgnored
    private var undoStack: [UndoEntry] = []

    @ObservationIgnored
    private var removedThreadIDs: Set<MailThreadID> = []

    @ObservationIgnored
    private var removedBundleTombstones: [String: LowAttentionBundle] = [:]

    @ObservationIgnored
    private var actionTail: Task<Void, Never>?

    @ObservationIgnored
    private var acceptedOperationIDs: Set<UUID> = []

    public init(
        service: any MailboxServing,
        accountID: MailAccountID? = nil,
        initialThreads: [CompanionThread] = PreviewMailboxFixtures.inbox,
        initialTotalCount: Int? = nil,
        initialLowAttentionBundle: LowAttentionBundle? = nil
    ) {
        let resolvedAccountID = accountID
            ?? initialThreads.first?.accountID
            ?? .preview
        let scopedThreads = initialThreads.filter {
            $0.accountID == resolvedAccountID
        }

        self.service = service
        self.accountID = resolvedAccountID
        inboxThreads = scopedThreads
        inboxCount = max(
            initialTotalCount ?? scopedThreads.count,
            scopedThreads.count
        )
        revision = 0
        lowAttentionBundle = initialLowAttentionBundle
    }

    public init(
        service: any MailboxServing,
        initialSnapshot: MailboxSnapshot
    ) {
        self.service = service
        accountID = initialSnapshot.accountID
        inboxThreads = initialSnapshot.inboxThreads
        inboxCount = initialSnapshot.totalCount
        revision = initialSnapshot.revision
        lowAttentionBundle = initialSnapshot.lowAttentionBundle
    }

    public convenience init() {
        self.init(
            service: PreviewMailboxService(),
            initialSnapshot: PreviewMailboxFixtures.inboxSnapshot
        )
    }

    public var priorityThreads: [CompanionThread] {
        inboxThreads
            .filter(\.isUrgent)
            .sorted {
                let lhsRank = $0.priorityRank ?? .max
                let rhsRank = $1.priorityRank ?? .max

                if lhsRank == rhsRank {
                    return $0.receivedAt > $1.receivedAt
                }
                return lhsRank < rhsRank
            }
    }

    /// Compatibility projection retained for the existing Watch UI.
    public var urgentThreads: [CompanionThread] {
        priorityThreads
    }

    public func threads(in split: InboxSplit) -> [CompanionThread] {
        guard let category = split.category else {
            return inboxThreads
        }

        if category == .priority {
            return inboxThreads
                .filter { $0.category == .priority }
                .sorted {
                    let lhsRank = $0.priorityRank ?? .max
                    let rhsRank = $1.priorityRank ?? .max

                    if lhsRank == rhsRank {
                        return $0.receivedAt > $1.receivedAt
                    }
                    return lhsRank < rhsRank
                }
        }

        return inboxThreads.filter { $0.category == category }
    }

    public func count(in split: InboxSplit) -> Int {
        threads(in: split).count
    }

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    /// Replaces the cache only after a successful fetch. A network or provider
    /// error therefore never blanks an inbox the user could already read.
    public func refresh() async {
        do {
            let snapshot = try await service.fetchInbox()

            guard snapshot.accountID == accountID else {
                throw MailWireError.accountMismatch(
                    expected: accountID,
                    actual: snapshot.accountID
                )
            }

            let snapshotThreadIDs = Set(snapshot.inboxThreads.map(\.id))
            let pendingRemovedCount = snapshot.inboxThreads.reduce(into: 0) {
                if removedThreadIDs.contains($1.id) {
                    $0 += 1
                }
            }
            let pendingBundleCount = removedBundleTombstones.values.reduce(
                into: 0
            ) { count, bundle in
                if snapshot.lowAttentionBundle?.id == bundle.id {
                    count += bundle.totalCount
                }
            }
            let removedBundleThreadIDs = Set(
                removedBundleTombstones.values.flatMap {
                    $0.visibleThreads.map(\.id)
                }
            )

            inboxThreads = snapshot.inboxThreads.filter {
                !removedThreadIDs.contains($0.id)
                    && !removedBundleThreadIDs.contains($0.id)
            }
            inboxCount = max(
                inboxThreads.count,
                snapshot.totalCount - pendingRemovedCount - pendingBundleCount
            )
            revision = snapshot.revision
            lowAttentionBundle = projectedLowAttentionBundle(
                from: snapshot.lowAttentionBundle
            )
            removedThreadIDs.formIntersection(snapshotThreadIDs)
            removedBundleTombstones = removedBundleTombstones.filter {
                snapshot.lowAttentionBundle?.id == $0.key
            }
            hasRefreshed = true
            refreshErrorMessage = nil
        } catch {
            refreshErrorMessage = error.localizedDescription
        }
    }

    /// Removes the thread synchronously, then commits through the provider
    /// boundary without gating the visible interaction.
    @discardableResult
    public func markDone(_ id: MailThreadID) -> Task<Void, Never>? {
        moveFromInbox(id, destination: .done)
    }

    /// Removes the thread synchronously, then commits a provider trash action.
    @discardableResult
    public func markTrash(_ id: MailThreadID) -> Task<Void, Never>? {
        moveFromInbox(id, destination: .trash)
    }

    /// Moves the thread to the local Later projection synchronously.
    @discardableResult
    public func markLater(
        _ id: MailThreadID,
        until: Date? = nil
    ) -> Task<Void, Never>? {
        moveFromInbox(id, destination: .later(until: until))
    }

    /// Pin the message the user reviewed before the operation leaves the device.
    @discardableResult
    public func sendReply(_ body: String, to thread: CompanionThread) -> Task<Void, Never>? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = thread.id
        guard !text.isEmpty, id.accountID == accountID,
              let target = thread.replyMessageID ?? (accountID == .preview ? id.providerID : nil),
              inboxThreads.contains(where: { $0.id == id && $0.replyMessageID == thread.replyMessageID })
        else {
            actionErrorMessage = "The conversation changed. Reopen it before replying."
            return nil
        }
        actionErrorMessage = nil
        return enqueue(.reply(threadID: id, messageID: target, body: text))
    }

    /// Queues a new outgoing message through the same serialized provider
    /// boundary as replies. The compose surface can clear immediately while a
    /// provider failure remains observable through `actionErrorMessage`.
    @discardableResult
    public func sendMessage(
        to recipients: [String],
        subject: String,
        body: String
    ) -> Task<Void, Never>? {
        let normalizedRecipients = recipients
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        let trimmedSubject = subject.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let trimmedBody = body.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !normalizedRecipients.isEmpty, !trimmedBody.isEmpty else {
            return nil
        }

        actionErrorMessage = nil
        return enqueue(
            .compose(
                recipients: normalizedRecipients,
                subject: trimmedSubject,
                body: trimmedBody
            )
        )
    }

    /// Archives the complete server-side bundle while removing only its
    /// bounded visible projection from the current UI.
    @discardableResult
    public func archiveLowAttentionBundle() -> Task<Void, Never>? {
        guard let bundleID = lowAttentionBundle?.id,
              prepareBundleArchive(bundleID: bundleID)
        else {
            return nil
        }

        actionErrorMessage = nil
        return enqueue(.archiveLowAttentionBundle(bundleID: bundleID))
    }

    @discardableResult
    public func unsubscribe(senderEmail: String) -> Task<Void, Never>? {
        let senderEmail = senderEmail.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !senderEmail.isEmpty else {
            return nil
        }

        unsubscribedSenderEmails.insert(senderEmail)
        actionErrorMessage = nil
        return enqueue(.unsubscribe(senderEmail: senderEmail))
    }

    /// Applies an operation received from another trusted surface, such as
    /// Apple Watch, without replacing its idempotency key or creation date.
    @discardableResult
    public func accept(_ operation: MailOperation) -> Task<Void, Never>? {
        guard operation.accountID == accountID,
              operation.hasConsistentAccountScope,
              acceptedOperationIDs.insert(operation.id).inserted
        else {
            return nil
        }

        guard applyOptimisticState(for: operation.action) else {
            acceptedOperationIDs.remove(operation.id)
            return nil
        }

        actionErrorMessage = nil
        return enqueueReserved(operation)
    }

    /// Restores the most recent mailbox move or bundle archive at its prior
    /// inbox position.
    @discardableResult
    public func undoLastAction() -> Task<Void, Never>? {
        guard let entry = undoStack.popLast() else {
            return nil
        }

        actionErrorMessage = nil

        switch entry {
        case let .move(thread, inboxIndex, destination, priorBundle):
            insert(thread, at: inboxIndex)
            removedThreadIDs.remove(thread.id)
            lowAttentionBundle = priorBundle
            inboxCount += 1

            if case .later = destination {
                laterThreads.removeAll { $0.id == thread.id }
            }

            switch destination {
            case .trash:
                return enqueue(.restoreTrash(threadID: thread.id))
            case .done, .later:
                return enqueue(.restoreInbox(threadID: thread.id))
            }

        case let .bundle(bundle, indexedThreads):
            restore(indexedThreads)
            inboxCount += bundle.totalCount
            lowAttentionBundle = bundle
            removedBundleTombstones.removeValue(forKey: bundle.id)
            return enqueue(.restoreLowAttentionBundle(bundleID: bundle.id))
        }
    }

    private func moveFromInbox(
        _ id: MailThreadID,
        destination: MoveDestination
    ) -> Task<Void, Never>? {
        guard prepareMove(id, destination: destination) else {
            return nil
        }

        switch destination {
        case .done:
            return enqueue(.done(threadID: id))
        case .trash:
            return enqueue(.trash(threadID: id))
        case let .later(until):
            return enqueue(.later(threadID: id, until: until))
        }
    }

    private func enqueue(_ action: MailAction) -> Task<Void, Never> {
        let operation = MailOperation(accountID: accountID, action: action)
        acceptedOperationIDs.insert(operation.id)
        return enqueueReserved(operation)
    }

    private func enqueueReserved(
        _ operation: MailOperation
    ) -> Task<Void, Never> {
        let previousTask = actionTail
        let service = service
        let task = Task { [weak self] in
            await previousTask?.value

            do {
                try await service.perform(operation)
                #if !os(watchOS)
                if case .reply(let id, _, _) = operation.action { self?.sentReplyThreadIDs.insert(id) }
                #endif
            } catch {
                await self?.handleFailure(of: operation, error: error)
            }
        }

        actionTail = task
        return task
    }

    private func handleFailure(
        of operation: MailOperation,
        error: any Error
    ) async {
        acceptedOperationIDs.remove(operation.id)
        actionErrorMessage = error.localizedDescription

        switch operation.action {
        case let .done(threadID),
             let .trash(threadID),
             let .later(threadID, _):
            guard let undoIndex = undoStack.lastIndex(where: {
                $0.movedThreadID == threadID
            }) else {
                return
            }

            let entry = undoStack.remove(at: undoIndex)
            rollback(entry)

        case let .reply(threadID, _, _):
            sentReplyThreadIDs.remove(threadID)

        case .compose:
            break

        case let .archiveLowAttentionBundle(bundleID):
            guard let undoIndex = undoStack.lastIndex(where: {
                $0.bundleID == bundleID
            }) else {
                return
            }

            let entry = undoStack.remove(at: undoIndex)
            rollback(entry)

        case let .unsubscribe(senderEmail):
            unsubscribedSenderEmails.remove(senderEmail)

        case .restoreInbox, .restoreTrash, .restoreLowAttentionBundle:
            // Gmail is authoritative after a failed Undo. Reconcile before
            // this operation task completes so the UI cannot indefinitely
            // claim a restore the provider rejected.
            await refresh()
        }
    }

    private func applyOptimisticState(for action: MailAction) -> Bool {
        switch action {
        case let .done(threadID):
            return prepareMove(threadID, destination: .done)

        case let .trash(threadID):
            return prepareMove(threadID, destination: .trash)

        case let .later(threadID, until):
            return prepareMove(
                threadID,
                destination: .later(until: until)
            )

        case let .reply(threadID, target, body):
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let current = inboxThreads.first(where: { $0.id == threadID }),
                  (current.replyMessageID ?? (accountID == .preview ? threadID.providerID : nil)) == target
            else {
                actionErrorMessage = "The conversation changed. Reopen it before replying."
                return false
            }
            return true

        case let .compose(recipients, _, body):
            return recipients.contains {
                !$0.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty
            } && !body.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty

        case let .restoreInbox(threadID):
            guard let index = undoStack.lastIndex(where: {
                $0.movedThreadID == threadID
                    && $0.moveDestination != .trash
            }) else {
                return false
            }

            rollback(undoStack.remove(at: index))
            return true

        case let .restoreTrash(threadID):
            guard let index = undoStack.lastIndex(where: {
                $0.movedThreadID == threadID
                    && $0.moveDestination == .trash
            }) else {
                return false
            }

            rollback(undoStack.remove(at: index))
            return true

        case let .archiveLowAttentionBundle(bundleID):
            return prepareBundleArchive(bundleID: bundleID)

        case let .restoreLowAttentionBundle(bundleID):
            guard let index = undoStack.lastIndex(where: {
                $0.bundleID == bundleID
            }) else {
                return false
            }

            rollback(undoStack.remove(at: index))
            return true

        case let .unsubscribe(senderEmail):
            guard !senderEmail.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                return false
            }

            unsubscribedSenderEmails.insert(senderEmail)
            return true
        }
    }

    private func prepareMove(
        _ id: MailThreadID,
        destination: MoveDestination
    ) -> Bool {
        guard id.accountID == accountID,
              let index = inboxThreads.firstIndex(where: { $0.id == id })
        else {
            return false
        }

        let thread = inboxThreads.remove(at: index)
        let priorBundle = lowAttentionBundle
        removedThreadIDs.insert(id)
        inboxCount = max(0, inboxCount - 1)
        lowAttentionBundle = removing(threadID: id, from: priorBundle)
        undoStack.append(
            .move(
                thread: thread,
                inboxIndex: index,
                destination: destination,
                priorBundle: priorBundle
            )
        )
        actionErrorMessage = nil

        if case .later = destination {
            laterThreads.insert(thread, at: 0)
        }

        return true
    }

    private func prepareBundleArchive(bundleID: String) -> Bool {
        guard let bundle = lowAttentionBundle,
              bundle.id == bundleID,
              bundle.accountID == accountID,
              bundle.totalCount > 0
        else {
            return false
        }

        let memberIDs = Set(bundle.visibleThreads.map(\.id))
        let indexedThreads = inboxThreads.enumerated().compactMap {
            memberIDs.contains($0.element.id)
                ? IndexedThread(index: $0.offset, thread: $0.element)
                : nil
        }
        inboxThreads.removeAll { memberIDs.contains($0.id) }
        inboxCount = max(0, inboxCount - bundle.totalCount)
        lowAttentionBundle = nil
        removedBundleTombstones[bundle.id] = bundle
        undoStack.append(
            .bundle(bundle: bundle, indexedThreads: indexedThreads)
        )
        return true
    }

    private func rollback(_ entry: UndoEntry) {
        switch entry {
        case let .move(thread, inboxIndex, destination, priorBundle):
            insert(thread, at: inboxIndex)
            removedThreadIDs.remove(thread.id)
            lowAttentionBundle = priorBundle
            inboxCount += 1

            if case .later = destination {
                laterThreads.removeAll { $0.id == thread.id }
            }

        case let .bundle(bundle, indexedThreads):
            restore(indexedThreads)
            inboxCount += bundle.totalCount
            lowAttentionBundle = bundle
            removedBundleTombstones.removeValue(forKey: bundle.id)
        }
    }

    private func insert(_ thread: CompanionThread, at index: Int) {
        guard !inboxThreads.contains(where: { $0.id == thread.id }) else {
            return
        }

        inboxThreads.insert(thread, at: min(index, inboxThreads.endIndex))
    }

    private func restore(_ indexedThreads: [IndexedThread]) {
        for item in indexedThreads.sorted(by: { $0.index < $1.index }) {
            insert(item.thread, at: item.index)
        }
    }

    private func removing(
        threadID: MailThreadID,
        from bundle: LowAttentionBundle?
    ) -> LowAttentionBundle? {
        guard let bundle,
              bundle.visibleThreads.contains(where: { $0.id == threadID })
        else {
            return bundle
        }

        return LowAttentionBundle(
            id: bundle.id,
            accountID: bundle.accountID,
            visibleThreads: bundle.visibleThreads.filter {
                $0.id != threadID
            },
            totalCount: max(0, bundle.totalCount - 1),
            explanation: bundle.explanation
        )
    }

    private func projectedLowAttentionBundle(
        from bundle: LowAttentionBundle?
    ) -> LowAttentionBundle? {
        guard let bundle,
              removedBundleTombstones[bundle.id] == nil
        else {
            return nil
        }

        let removedCount = bundle.visibleThreads.reduce(into: 0) {
            if removedThreadIDs.contains($1.id) {
                $0 += 1
            }
        }

        return LowAttentionBundle(
            id: bundle.id,
            accountID: bundle.accountID,
            visibleThreads: bundle.visibleThreads.filter {
                !removedThreadIDs.contains($0.id)
            },
            totalCount: max(0, bundle.totalCount - removedCount),
            explanation: bundle.explanation
        )
    }
}

private enum MoveDestination: Equatable {
    case done
    case trash
    case later(until: Date?)
}

private struct IndexedThread {
    let index: Int
    let thread: CompanionThread
}

private enum UndoEntry {
    case move(
        thread: CompanionThread,
        inboxIndex: Int,
        destination: MoveDestination,
        priorBundle: LowAttentionBundle?
    )
    case bundle(
        bundle: LowAttentionBundle,
        indexedThreads: [IndexedThread]
    )

    var movedThreadID: MailThreadID? {
        guard case let .move(thread, _, _, _) = self else {
            return nil
        }
        return thread.id
    }

    var moveDestination: MoveDestination? {
        guard case let .move(_, _, destination, _) = self else {
            return nil
        }
        return destination
    }

    var bundleID: String? {
        guard case let .bundle(bundle, _) = self else {
            return nil
        }
        return bundle.id
    }
}
