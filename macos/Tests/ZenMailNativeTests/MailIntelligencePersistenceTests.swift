// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Intelligence Persistence Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite("Mail intelligence persistence")
struct MailIntelligencePersistenceTests {
    @Test func classificationAndSummaryRemainAccountScopedForCollidingIDs() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertSyncedThread(snapshot(accountID: "account-a"))
        try persistence.upsertSyncedThread(snapshot(accountID: "account-b"))

        try persistence.persistIntelligenceCategory(
            .transactions,
            sourceMessageID: "message-1",
            accountID: "account-a",
            threadID: "thread-1"
        )
        try persistence.persistIntelligenceSummary(
            "A short receipt summary.",
            accountID: "account-a",
            gmailMessageID: "message-1"
        )

        let threadA = try #require(persistence.threadProjection(accountID: "account-a", mailbox: .inbox).first)
        let threadB = try #require(persistence.threadProjection(accountID: "account-b", mailbox: .inbox).first)
        let messageA = try #require(persistence.messageProjection(accountID: "account-a", threadID: "thread-1").first)
        let messageB = try #require(persistence.messageProjection(accountID: "account-b", threadID: "thread-1").first)

        #expect(threadA.smartCategory == "transactions")
        #expect(threadB.smartCategory == nil)
        #expect(messageA.summaryText == "A short receipt summary.")
        #expect(messageB.summaryText == nil)
    }

    @Test func syncUpsertPreservesExistingIntelligence() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertSyncedThread(snapshot(accountID: "account-a", snippet: "First"))
        try persistence.persistIntelligenceCategory(
            .newsletters,
            sourceMessageID: "message-1",
            accountID: "account-a",
            threadID: "thread-1"
        )
        try persistence.persistIntelligenceSummary(
            "Cached summary",
            accountID: "account-a",
            gmailMessageID: "message-1"
        )

        try persistence.upsertSyncedThread(snapshot(accountID: "account-a", snippet: "Updated"))

        let thread = try #require(persistence.threadProjection(accountID: "account-a", mailbox: .inbox).first)
        let message = try #require(persistence.messageProjection(accountID: "account-a", threadID: "thread-1").first)
        #expect(thread.smartCategory == "newsletters")
        #expect(message.summaryText == "Cached summary")
    }

    @Test func legacyUnversionedCategoryIsNotProjectedAsSmartClassification() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertSyncedThread(snapshot(accountID: "account-a"))
        let context = persistence.container.viewContext
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.fetchLimit = 1
            let thread = try #require(context.fetch(request).first)
            thread.setValue("receipts", forKey: "aiCategory")
            try context.save()
        }

        let thread = try #require(
            persistence.threadProjection(accountID: "account-a", mailbox: .inbox).first
        )
        #expect(thread.smartCategory == nil)
    }

    private func snapshot(accountID: String, snippet: String = "Receipt attached") -> MailSyncThreadSnapshot {
        let message = MailSyncMessageSnapshot(
            gmailMessageID: "message-1",
            threadID: "thread-1",
            rfcMessageID: "<message-1@example.test>",
            inReplyTo: nil,
            references: [],
            senderName: "Sender",
            senderEmail: "sender@example.test",
            recipients: [],
            date: Date(timeIntervalSince1970: 1_700_000_000),
            subject: "Your receipt",
            bodyPreview: snippet,
            bodyHTML: "<p>\(snippet)</p>",
            bodyText: snippet,
            sanitizedHTML: "<p>\(snippet)</p>",
            labels: ["INBOX"]
        )
        return MailSyncThreadSnapshot(
            accountID: accountID,
            threadID: "thread-1",
            historyID: "1",
            subject: "Your receipt",
            snippet: snippet,
            labels: ["INBOX"],
            categories: [],
            unread: true,
            starred: false,
            archived: false,
            lastMessageAt: message.date,
            messages: [message],
            attachments: []
        )
    }
}

@Suite("Mail intelligence coordinator")
struct MailIntelligenceCoordinatorTests {
    @Test func optionalMaintenanceRunsOnlyWhenPowerAndThermalStatePermitIt() {
        #expect(BackgroundMaintenanceEligibility.shouldRun(isLowPowerModeEnabled: false, thermalState: .nominal))
        #expect(BackgroundMaintenanceEligibility.shouldRun(isLowPowerModeEnabled: false, thermalState: .fair))
        #expect(!BackgroundMaintenanceEligibility.shouldRun(isLowPowerModeEnabled: true, thermalState: .nominal))
        #expect(!BackgroundMaintenanceEligibility.shouldRun(isLowPowerModeEnabled: false, thermalState: .serious))
        #expect(!BackgroundMaintenanceEligibility.shouldRun(isLowPowerModeEnabled: false, thermalState: .critical))
    }

    @Test func duplicatePostSyncWorkClassifiesOnceAndPersistsTheResult() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let snapshot = intelligenceSnapshot(
            accountID: "account-a",
            threadID: "thread-1",
            messageID: "message-1",
            gmailImportant: true
        )
        try persistence.upsertSyncedThread(snapshot)
        let provider = RecordingMailIntelligenceProvider(result: .transactions)
        let coordinator = MailIntelligenceCoordinator(
            provider: provider,
            persistence: persistence,
            classificationEnabled: { true }
        )

        await coordinator.enqueueClassification(forNewMail: snapshot)
        await coordinator.enqueueClassification(forNewMail: snapshot)
        await coordinator.waitForClassification()

        #expect(await provider.classificationCallCount == 1)
        #expect(await provider.gmailImportantInputs == [true])
        #expect(try persistence.intelligenceCategory(accountID: "account-a", threadID: "thread-1") == .transactions)
    }

    @Test func unavailableOrDisabledClassificationNeverCallsTheProvider() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let disabledSnapshot = intelligenceSnapshot(accountID: "account-a", threadID: "disabled", messageID: "message-disabled")
        let unavailableSnapshot = intelligenceSnapshot(accountID: "account-a", threadID: "unavailable", messageID: "message-unavailable")
        try persistence.upsertSyncedThread(disabledSnapshot)
        try persistence.upsertSyncedThread(unavailableSnapshot)
        let disabledProvider = RecordingMailIntelligenceProvider(result: .notifications)
        let unavailableProvider = RecordingMailIntelligenceProvider(
            availability: .modelNotReady,
            result: .notifications
        )
        let disabled = MailIntelligenceCoordinator(
            provider: disabledProvider,
            persistence: persistence,
            classificationEnabled: { false }
        )
        let unavailable = MailIntelligenceCoordinator(
            provider: unavailableProvider,
            persistence: persistence,
            classificationEnabled: { true }
        )

        await disabled.enqueueClassification(forNewMail: disabledSnapshot)
        await unavailable.enqueueClassification(forNewMail: unavailableSnapshot)
        await disabled.waitForClassification()
        await unavailable.waitForClassification()

        #expect(await disabledProvider.classificationCallCount == 0)
        #expect(await unavailableProvider.classificationCallCount == 0)
    }

    @Test func queuedClassificationRunsOneInferenceAtATime() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let first = intelligenceSnapshot(accountID: "account-a", threadID: "thread-1", messageID: "message-1")
        let second = intelligenceSnapshot(accountID: "account-a", threadID: "thread-2", messageID: "message-2")
        try persistence.upsertSyncedThread(first)
        try persistence.upsertSyncedThread(second)
        let provider = RecordingMailIntelligenceProvider(result: .priority, delay: .milliseconds(20))
        let coordinator = MailIntelligenceCoordinator(
            provider: provider,
            persistence: persistence,
            classificationEnabled: { true }
        )

        await coordinator.enqueueClassification(forNewMail: first)
        await coordinator.enqueueClassification(forNewMail: second)
        await coordinator.waitForClassification()

        #expect(await provider.maximumConcurrentClassifications == 1)
    }

    @Test func newerIncomingMessageCanReplaceTheThreadsEarlierClassification() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let latest = intelligenceSnapshot(
            accountID: "account-a",
            threadID: "thread-1",
            messageID: "message-2"
        )
        try persistence.upsertSyncedThread(latest)
        try persistence.persistIntelligenceCategory(
            .personal,
            sourceMessageID: "message-1",
            accountID: "account-a",
            threadID: "thread-1"
        )
        let provider = RecordingMailIntelligenceProvider(result: .priority)
        let coordinator = MailIntelligenceCoordinator(
            provider: provider,
            persistence: persistence,
            classificationEnabled: { true }
        )

        await coordinator.enqueueClassification(forNewMail: latest)
        await coordinator.waitForClassification()

        #expect(await provider.classificationCallCount == 1)
        #expect(try persistence.intelligenceClassification(
            accountID: "account-a",
            threadID: "thread-1"
        ) == MailIntelligenceClassification(
            sourceMessageID: "message-2",
            category: .priority
        ))
    }
}

@Suite("Native mail intelligence summaries")
struct NativeMailIntelligenceSummaryTests {
    @Test func cachedSummaryReturnsImmediatelyWithoutCallingTheModel() async throws {
        let persistence = try summaryPersistence(accountID: "account-a")
        try persistence.persistIntelligenceSummary(
            "Cached summary",
            accountID: "account-a",
            gmailMessageID: "message-1"
        )
        let provider = SummaryMailIntelligenceProvider(snapshots: ["Generated summary"])
        let engine = NativeZenMailEngine(
            persistence: persistence,
            mailIntelligenceProvider: provider
        )

        let snapshots = try await collect(
            engine.summarizeMessage(
                messageID: "message-1",
                threadID: "thread-1",
                accountID: "account-a"
            )
        )

        #expect(snapshots == ["Cached summary"])
        #expect(await provider.summaryCallCount == 0)
    }

    @Test func completedStreamPersistsOnlyItsFinalSnapshotForTheExactMessage() async throws {
        let persistence = try summaryPersistence(accountID: "account-a")
        let provider = SummaryMailIntelligenceProvider(snapshots: ["First", "Final summary"])
        let engine = NativeZenMailEngine(
            persistence: persistence,
            mailIntelligenceProvider: provider
        )

        let snapshots = try await collect(
            engine.summarizeMessage(
                messageID: "message-1",
                threadID: "thread-1",
                accountID: "account-a"
            )
        )
        let message = try #require(
            persistence.messageProjection(accountID: "account-a", threadID: "thread-1").first
        )

        #expect(snapshots == ["First", "Final summary"])
        #expect(message.summaryText == "Final summary")
        #expect(await provider.summaryCallCount == 1)
    }

    @Test func failedStreamDoesNotPersistPartialModelOutput() async throws {
        let persistence = try summaryPersistence(accountID: "account-a")
        let provider = SummaryMailIntelligenceProvider(
            snapshots: ["Partial summary"],
            failureAfterSnapshots: true
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            mailIntelligenceProvider: provider
        )

        var didThrow = false
        do {
            _ = try await collect(
                engine.summarizeMessage(
                    messageID: "message-1",
                    threadID: "thread-1",
                    accountID: "account-a"
                )
            )
        } catch {
            didThrow = true
        }
        let message = try #require(
            persistence.messageProjection(accountID: "account-a", threadID: "thread-1").first
        )

        #expect(didThrow)
        #expect(message.summaryText == nil)
    }

    @Test func cancelledStreamDoesNotPersistPartialModelOutput() async throws {
        let persistence = try summaryPersistence(accountID: "account-a")
        let provider = SummaryMailIntelligenceProvider(
            snapshots: ["Partial summary", "Final summary"],
            pauseAfterFirstSnapshot: true
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            mailIntelligenceProvider: provider
        )
        let stream = engine.summarizeMessage(
            messageID: "message-1",
            threadID: "thread-1",
            accountID: "account-a"
        )

        let consumer = Task {
            for try await _ in stream {}
        }
        while await provider.summaryCallCount == 0 {
            await Task.yield()
        }
        await Task.yield()
        consumer.cancel()
        _ = try? await consumer.value
        let message = try #require(
            persistence.messageProjection(accountID: "account-a", threadID: "thread-1").first
        )

        #expect(message.summaryText == nil)
    }

    private func collect(
        _ stream: AsyncThrowingStream<String, Error>
    ) async throws -> [String] {
        var values = [String]()
        for try await value in stream { values.append(value) }
        return values
    }

    private func summaryPersistence(accountID: String) throws -> MailPersistenceController {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(
                id: accountID,
                email: "person@example.test",
                displayName: "Person",
                avatarColor: "#505058"
            ),
            makeActive: true
        )
        try persistence.upsertSyncedThread(
            intelligenceSnapshot(
                accountID: accountID,
                threadID: "thread-1",
                messageID: "message-1"
            )
        )
        try persistence.setMetaValue(accountID: "", key: "ai_summaries_enabled", value: "1")
        return persistence
    }
}

private actor SummaryMailIntelligenceProvider: MailIntelligenceProviding {
    nonisolated let availability: MailIntelligenceAvailability = .available
    nonisolated let snapshots: [String]
    nonisolated let failureAfterSnapshots: Bool
    nonisolated let pauseAfterFirstSnapshot: Bool
    private(set) var summaryCallCount = 0

    init(
        snapshots: [String],
        failureAfterSnapshots: Bool = false,
        pauseAfterFirstSnapshot: Bool = false
    ) {
        self.snapshots = snapshots
        self.failureAfterSnapshots = failureAfterSnapshots
        self.pauseAfterFirstSnapshot = pauseAfterFirstSnapshot
    }

    func classify(
        subject: String,
        bodyText: String?,
        gmailImportant: Bool
    ) async throws -> MailIntelligenceCategory {
        .notifications
    }

    nonisolated func summarize(
        subject: String,
        bodyText: String,
        languageCode: String?
    ) -> AsyncThrowingStream<String, Error> {
        return AsyncThrowingStream { continuation in
            Task {
                await recordSummaryCall()
                for (index, snapshot) in snapshots.enumerated() {
                    continuation.yield(snapshot)
                    if index == 0, pauseAfterFirstSnapshot {
                        do {
                            try await Task.sleep(for: .seconds(60))
                        } catch {
                            continuation.finish(throwing: error)
                            return
                        }
                    }
                }
                if failureAfterSnapshots {
                    continuation.finish(throwing: SummaryProviderError.failed)
                } else {
                    continuation.finish()
                }
            }
        }
    }

    private func recordSummaryCall() {
        summaryCallCount += 1
    }
}

private enum SummaryProviderError: Error {
    case failed
}

private actor RecordingMailIntelligenceProvider: MailIntelligenceProviding {
    nonisolated let availability: MailIntelligenceAvailability
    private let result: MailIntelligenceCategory
    private let delay: Duration
    private(set) var classificationCallCount = 0
    private(set) var maximumConcurrentClassifications = 0
    private(set) var gmailImportantInputs: [Bool] = []
    private var activeClassifications = 0

    init(
        availability: MailIntelligenceAvailability = .available,
        result: MailIntelligenceCategory,
        delay: Duration = .zero
    ) {
        self.availability = availability
        self.result = result
        self.delay = delay
    }

    func classify(
        subject: String,
        bodyText: String?,
        gmailImportant: Bool
    ) async throws -> MailIntelligenceCategory {
        classificationCallCount += 1
        gmailImportantInputs.append(gmailImportant)
        activeClassifications += 1
        maximumConcurrentClassifications = max(maximumConcurrentClassifications, activeClassifications)
        if delay > .zero { try await Task.sleep(for: delay) }
        activeClassifications -= 1
        return result
    }

    nonisolated func summarize(
        subject: String,
        bodyText: String,
        languageCode: String?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private func intelligenceSnapshot(
    accountID: String,
    threadID: String,
    messageID: String,
    date: Date = Date(timeIntervalSince1970: 1_700_000_000),
    gmailImportant: Bool = false
) -> MailSyncThreadSnapshot {
    let labels = gmailImportant ? ["INBOX", "IMPORTANT"] : ["INBOX"]
    let message = MailSyncMessageSnapshot(
        gmailMessageID: messageID,
        threadID: threadID,
        rfcMessageID: nil,
        inReplyTo: nil,
        references: [],
        senderName: "Sender",
        senderEmail: "sender@example.test",
        recipients: [],
        date: date,
        subject: "Subject \(threadID)",
        bodyPreview: "Body",
        bodyHTML: "<p>Body</p>",
        bodyText: "Body",
        sanitizedHTML: "<p>Body</p>",
        labels: labels
    )
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: threadID,
        historyID: "1",
        subject: message.subject,
        snippet: "Body",
        labels: labels,
        categories: [],
        unread: true,
        starred: false,
        archived: false,
        lastMessageAt: message.date,
        messages: [message],
        attachments: []
    )
}
