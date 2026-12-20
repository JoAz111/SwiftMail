import Foundation

public enum PreviewMailboxFixtures {
    public static let accountID = MailAccountID.preview

    public static let westsidePractice = CompanionThread(
        id: "westside-practice",
        accountID: accountID,
        sender: "Harbor School",
        senderEmail: "office@harborschool.example",
        subject: "Pickup location changed today",
        body: """
        Hi families,

        Construction is blocking the main drive this afternoon, so pickup will move to the east entrance.

        Staff will meet students there at 4:30 PM. Please reply if someone different is collecting your child.

        Thank you,
        Harbor School
        """,
        preview: "Pickup moves to the east entrance at 4:30 PM.",
        recipients: ["You"],
        priority: .high,
        category: .priority,
        isUnread: true,
        priorityRank: 2,
        urgencyReason: "Family · Today",
        receivedAt: Date(timeIntervalSince1970: 1_785_225_800)
    )

    public static let danaAustin = CompanionThread(
        id: "atlas-team-visit",
        accountID: accountID,
        sender: "Priya Shah",
        senderEmail: "priya@northstar.example",
        subject: "Final check on the release plan",
        body: """
        The release notes and rollout checklist are ready. Can you confirm that we should publish at 2 PM?

        I can hold the rollout if you want another review, but the team is ready on our side.
        """,
        preview: "A yes or no keeps today’s release on schedule.",
        recipients: ["You"],
        priority: .high,
        category: .priority,
        isUnread: true,
        isStarred: true,
        priorityRank: 0,
        urgencyReason: "Release timing · Today",
        receivedAt: Date(timeIntervalSince1970: 1_785_222_200)
    )

    public static let mayaApproval = CompanionThread(
        id: "approve-launch",
        accountID: accountID,
        sender: "Alex Morgan",
        senderEmail: "alex@meridian.example",
        subject: "Budget decision before noon",
        body: "The vendor can hold annual pricing until noon. Should I approve the annual plan or keep us monthly?",
        preview: "A quick choice locks in the lower rate.",
        recipients: ["You"],
        priority: .high,
        category: .priority,
        isUnread: true,
        priorityRank: 1,
        urgencyReason: "Decision · Today",
        receivedAt: Date(timeIntervalSince1970: 1_785_138_600)
    )

    public static let jordanDinner = CompanionThread(
        id: "jordan-dinner",
        accountID: accountID,
        sender: "Jordan Lee",
        senderEmail: "jordan@cedar.example",
        subject: "Dinner next Thursday?",
        body: "Are you free around 7? I found a place near the park.",
        preview: "Checking whether Thursday evening works.",
        recipients: ["You"],
        priority: .normal,
        category: .personal,
        isUnread: true,
        receivedAt: Date(timeIntervalSince1970: 1_785_218_600)
    )

    public static let cedarCourtyard = CompanionThread(
        id: "cedar-courtyard",
        accountID: accountID,
        sender: "Cedar House",
        senderEmail: "hello@cedarhouse.example",
        subject: "Notes from the courtyard",
        body: "A short note with the details we discussed last week.",
        preview: "A general update with no immediate action.",
        recipients: ["You"],
        priority: .normal,
        category: .other,
        isUnread: false,
        receivedAt: Date(timeIntervalSince1970: 1_785_171_000)
    )

    /// A varied set of lower-priority messages for split-Inbox previews.
    public static let lowAttentionVisibleThreads: [CompanionThread] = [
        CompanionThread(
            id: "northlane-spring-sale",
            accountID: accountID,
            sender: "North Coast Goods",
            senderEmail: "members@northcoast.example",
            subject: "Member pricing ends tonight",
            body: "Your member pricing is available through midnight.",
            preview: "Seasonal offer · no reply needed",
            recipients: ["You"],
            priority: .lowAttention,
            category: .promotions,
            isUnread: true,
            receivedAt: Date(timeIntervalSince1970: 1_785_240_420)
        ),
        CompanionThread(
            id: "northlane-order-review",
            accountID: accountID,
            sender: "ParcelPost",
            senderEmail: "tracking@parcelpost.example",
            subject: "Your desk lamp has shipped",
            body: "Order ZM-1842 is on the way and is expected Friday.",
            preview: "Arrives Friday · tracking available",
            recipients: ["You"],
            priority: .lowAttention,
            category: .transactions,
            isUnread: false,
            receivedAt: Date(timeIntervalSince1970: 1_785_231_060)
        ),
        CompanionThread(
            id: "brightfund-form-submission",
            accountID: accountID,
            sender: "BrightDesk",
            senderEmail: "security@brightdesk.example",
            subject: "New sign-in to your workspace",
            body: "A new sign-in was detected from Safari on Mac.",
            preview: "Safari on Mac · Toronto · 12:08 PM",
            recipients: ["You"],
            priority: .lowAttention,
            category: .notifications,
            isUnread: true,
            receivedAt: Date(timeIntervalSince1970: 1_785_237_300)
        ),
        CompanionThread(
            id: "veloroute-flight-deals",
            accountID: accountID,
            sender: "Wayfinder",
            senderEmail: "offers@wayfinder.example",
            subject: "Early fares for autumn",
            body: "A small set of autumn fares is now available.",
            preview: "Travel offer · no reply needed",
            recipients: ["You"],
            priority: .lowAttention,
            category: .promotions,
            isUnread: false,
            receivedAt: Date(timeIntervalSince1970: 1_785_142_800)
        ),
        CompanionThread(
            id: "veloroute-next-trip",
            accountID: accountID,
            sender: "Field Notes",
            senderEmail: "hello@fieldnotes.example",
            subject: "A calmer way to plan the week",
            body: "This week: a five-minute reset for the work ahead.",
            preview: "Five-minute read · weekly newsletter",
            recipients: ["You"],
            priority: .lowAttention,
            category: .newsletters,
            isUnread: false,
            receivedAt: Date(timeIntervalSince1970: 1_785_056_400)
        ),
    ]

    public static let lowAttentionBundle = LowAttentionBundle(
        id: "preview-low-attention",
        accountID: accountID,
        visibleThreads: lowAttentionVisibleThreads,
        totalCount: 6,
        explanation: "Grouped because you rarely reply to these senders."
    )

    /// Zen Mode follows inbox order, while Priority Brief uses `priorityRank`.
    public static let inbox: [CompanionThread] = [
        westsidePractice,
        danaAustin,
        mayaApproval,
        jordanDinner,
        cedarCourtyard,
    ] + lowAttentionVisibleThreads

    public static let priorityThreads: [CompanionThread] = [
        danaAustin,
        mayaApproval,
        westsidePractice,
    ]

    public static let inboxSnapshot = MailboxSnapshot(
        accountID: accountID,
        inboxThreads: inbox,
        fetchedAt: Date(timeIntervalSince1970: 1_785_229_200),
        revision: 1,
        totalCount: 11,
        lowAttentionBundle: lowAttentionBundle
    )
}

/// An in-memory service for previews, simulators, and deterministic tests. It
/// applies the same versioned operation envelope expected by live adapters.
public actor PreviewMailboxService: MailboxServing {
    private let accountID: MailAccountID
    private var inboxThreads: [CompanionThread]
    private var lowAttentionBundle: LowAttentionBundle?
    private var totalCount: Int
    private var revision: UInt64
    private var operationLog: [MailOperation] = []
    private var processedOperationIDs: Set<UUID> = []
    private var removedThreads: [MailThreadID: RemovedThread] = [:]
    private var archivedBundles: [String: ArchivedBundle] = [:]
    private var unsubscribedSenders: Set<String> = []

    public init() {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        accountID = snapshot.accountID
        inboxThreads = snapshot.inboxThreads
        lowAttentionBundle = snapshot.lowAttentionBundle
        totalCount = snapshot.totalCount
        revision = snapshot.revision
    }

    public init(threads: [CompanionThread]) {
        let accountID = threads.first?.accountID ?? .preview
        self.accountID = accountID
        inboxThreads = threads.filter { $0.accountID == accountID }
        lowAttentionBundle = nil
        totalCount = inboxThreads.count
        revision = 0
    }

    public init(snapshot: MailboxSnapshot) {
        accountID = snapshot.accountID
        inboxThreads = snapshot.inboxThreads.filter {
            $0.accountID == snapshot.accountID
        }
        lowAttentionBundle = snapshot.lowAttentionBundle
        totalCount = snapshot.totalCount
        revision = snapshot.revision
    }

    public func fetchInbox() async throws -> MailboxSnapshot {
        MailboxSnapshot(
            accountID: accountID,
            inboxThreads: inboxThreads,
            revision: revision,
            totalCount: totalCount,
            lowAttentionBundle: lowAttentionBundle
        )
    }

    public func perform(_ operation: MailOperation) async throws {
        guard operation.accountID == accountID else {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: operation.accountID
            )
        }

        guard processedOperationIDs.insert(operation.id).inserted else {
            return
        }

        operationLog.append(operation)

        switch operation.action {
        case let .done(threadID),
             let .trash(threadID),
             let .later(threadID, _):
            removeThread(threadID)

        case .reply, .compose:
            break

        case let .restoreInbox(threadID),
             let .restoreTrash(threadID):
            restoreThread(threadID)

        case let .archiveLowAttentionBundle(bundleID):
            archiveBundle(bundleID)

        case let .restoreLowAttentionBundle(bundleID):
            restoreBundle(bundleID)

        case let .unsubscribe(senderEmail):
            unsubscribedSenders.insert(senderEmail)
        }

        revision &+= 1
    }

    public func recordedOperations() -> [MailOperation] {
        operationLog
    }

    public func recordedActions() -> [MailAction] {
        operationLog.map(\.action)
    }

    public func unsubscribedSenderEmails() -> Set<String> {
        unsubscribedSenders
    }

    private func removeThread(_ threadID: MailThreadID) {
        guard let index = inboxThreads.firstIndex(where: { $0.id == threadID })
        else {
            return
        }

        let thread = inboxThreads.remove(at: index)
        let priorBundle = lowAttentionBundle
        removedThreads[threadID] = RemovedThread(
            thread: thread,
            inboxIndex: index,
            priorBundle: priorBundle
        )
        totalCount = max(0, totalCount - 1)

        guard let bundle = lowAttentionBundle,
              bundle.visibleThreads.contains(where: { $0.id == threadID })
        else {
            return
        }

        lowAttentionBundle = LowAttentionBundle(
            id: bundle.id,
            accountID: bundle.accountID,
            visibleThreads: bundle.visibleThreads.filter {
                $0.id != threadID
            },
            totalCount: max(0, bundle.totalCount - 1),
            explanation: bundle.explanation
        )
    }

    private func restoreThread(_ threadID: MailThreadID) {
        guard let removed = removedThreads.removeValue(forKey: threadID) else {
            return
        }

        let index = min(removed.inboxIndex, inboxThreads.endIndex)
        inboxThreads.insert(removed.thread, at: index)
        lowAttentionBundle = removed.priorBundle
        totalCount += 1
    }

    private func archiveBundle(_ bundleID: String) {
        guard let bundle = lowAttentionBundle, bundle.id == bundleID else {
            return
        }

        let memberIDs = Set(bundle.visibleThreads.map(\.id))
        let indexedThreads = inboxThreads.enumerated().compactMap {
            memberIDs.contains($0.element.id)
                ? IndexedThread(index: $0.offset, thread: $0.element)
                : nil
        }
        archivedBundles[bundleID] = ArchivedBundle(
            bundle: bundle,
            indexedThreads: indexedThreads
        )
        inboxThreads.removeAll { memberIDs.contains($0.id) }
        lowAttentionBundle = nil
        totalCount = max(0, totalCount - bundle.totalCount)
    }

    private func restoreBundle(_ bundleID: String) {
        guard let archived = archivedBundles.removeValue(forKey: bundleID)
        else {
            return
        }

        for item in archived.indexedThreads.sorted(by: { $0.index < $1.index }) {
            let index = min(item.index, inboxThreads.endIndex)
            inboxThreads.insert(item.thread, at: index)
        }

        lowAttentionBundle = archived.bundle
        totalCount += archived.bundle.totalCount
    }
}

private struct RemovedThread: Sendable {
    let thread: CompanionThread
    let inboxIndex: Int
    let priorBundle: LowAttentionBundle?
}

private struct IndexedThread: Sendable {
    let index: Int
    let thread: CompanionThread
}

private struct ArchivedBundle: Sendable {
    let bundle: LowAttentionBundle
    let indexedThreads: [IndexedThread]
}
