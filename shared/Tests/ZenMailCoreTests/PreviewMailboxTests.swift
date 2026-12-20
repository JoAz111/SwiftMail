import Foundation
import Testing
@testable import ZenMailCore

@Suite("ZenMail preview mailbox")
struct PreviewMailboxTests {
    @Test("Low-attention rows remain a bounded projection")
    func lowAttentionProjection() {
        let bundle = PreviewMailboxFixtures.lowAttentionBundle

        #expect(bundle.visibleThreads.count == 5)
        #expect(bundle.totalCount == 6)
        #expect(bundle.isBoundedProjection)
        #expect(bundle.hasConsistentAccountScope)
        #expect(bundle.visibleThreads.map(\.subject) == [
            "Member pricing ends tonight",
            "Your desk lamp has shipped",
            "New sign-in to your workspace",
            "Early fares for autumn",
            "A calmer way to plan the week",
        ])
        #expect(bundle.visibleThreads.map(\.preview) == [
            "Seasonal offer · no reply needed",
            "Arrives Friday · tracking available",
            "Safari on Mac · Toronto · 12:08 PM",
            "Travel offer · no reply needed",
            "Five-minute read · weekly newsletter",
        ])
        #expect(bundle.senderEmails == [
            "members@northcoast.example",
            "tracking@parcelpost.example",
            "security@brightdesk.example",
            "offers@wayfinder.example",
            "hello@fieldnotes.example",
        ])
    }

    @Test("Every ZenMail split is represented in preview data")
    func inboxProjectionCount() {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot

        #expect(snapshot.inboxThreads.count == 10)
        #expect(snapshot.totalCount == 11)
        #expect(snapshot.lowAttentionBundle?.totalCount == 6)
        #expect(snapshot.hasConsistentAccountScope)
        #expect(PreviewMailboxFixtures.priorityThreads.count == 3)
        #expect(Set(snapshot.inboxThreads.map(\.category)) == Set(MailCategory.allCases))
    }

    @Test("Preview service preserves first delivery order and deduplicates IDs")
    func previewServiceDeduplicatesOperations() async throws {
        let service = PreviewMailboxService()
        let firstID = try #require(
            UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")
        )
        let secondID = try #require(
            UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")
        )
        let first = MailOperation(
            id: firstID,
            accountID: PreviewMailboxFixtures.accountID,
            action: .done(
                threadID: PreviewMailboxFixtures.westsidePractice.id
            )
        )
        let second = MailOperation(
            id: secondID,
            accountID: PreviewMailboxFixtures.accountID,
            action: .unsubscribe(senderEmail: "members@northcoast.example")
        )

        try await service.perform(first)
        try await service.perform(second)
        try await service.perform(first)

        #expect(await service.recordedOperations().map(\.id) == [
            firstID,
            secondID,
        ])
        #expect(await service.recordedActions() == [
            first.action,
            second.action,
        ])
    }

    @Test("Preview service distinguishes trash from untrash")
    func previewServiceTrashRoundTrip() async throws {
        let service = PreviewMailboxService()
        let threadID = PreviewMailboxFixtures.westsidePractice.id

        try await service.perform(
            MailOperation(
                accountID: PreviewMailboxFixtures.accountID,
                action: .trash(threadID: threadID)
            )
        )
        #expect(
            try await service.fetchInbox().inboxThreads.allSatisfy {
                $0.id != threadID
            }
        )

        try await service.perform(
            MailOperation(
                accountID: PreviewMailboxFixtures.accountID,
                action: .restoreTrash(threadID: threadID)
            )
        )
        #expect(
            try await service.fetchInbox().inboxThreads.contains {
                $0.id == threadID
            }
        )
    }
}
