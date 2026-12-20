// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Sync Persistence Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import CoreData
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct MailSyncPersistenceTests {
    @Test func upsertSyncedThreadPersistsProjectionRows() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let snapshot = makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX", "UNREAD"])

        try controller.upsertSyncedThread(snapshot)

        let threads = try controller.threadProjection(accountID: "acct-1", mailbox: .inbox)
        #expect(threads.map(\.id) == ["thread-1"])
        #expect(threads.first?.senderEmail == "ada@example.com")
        #expect(threads.first?.participantNames == ["Ada Lovelace"])
        #expect(threads.first?.isUnread == true)
        let messages = try controller.messageProjection(accountID: "acct-1", threadID: "thread-1")
        #expect(messages.map(\.gmailMessageID) == ["msg-1"])
    }

    @Test func upsertSyncedThreadRoundTripsCalendarInvite() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let invite = try #require(ICSInviteParser().parse(Data("""
        BEGIN:VCALENDAR
        METHOD:REQUEST
        BEGIN:VEVENT
        UID:persisted-uid
        DTSTART:20260101T100000Z
        DTEND:20260101T110000Z
        SUMMARY:Persisted planning
        END:VEVENT
        END:VCALENDAR
        """.utf8)))
        let snapshot = makeSyncSnapshot(
            threadID: "thread-invite",
            messageID: "msg-invite",
            labels: ["INBOX"],
            calendarInvite: invite
        )

        try controller.upsertSyncedThread(snapshot)

        let messages = try controller.messageProjection(accountID: "acct-1", threadID: "thread-invite")
        #expect(messages.first?.calendarInvite == invite)
    }

    @Test func messageProjectionPreservesGmailDraftState() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let snapshot = makeSyncSnapshot(
            threadID: "thread-draft",
            messageID: "msg-draft",
            labels: ["DRAFT"]
        )

        try controller.upsertSyncedThread(snapshot)

        let messages = try controller.messageProjection(
            accountID: "acct-1",
            threadID: "thread-draft"
        )
        #expect(messages.first?.isDraft == true)
    }

    @Test func userLabelProjectionMatchesExactIDWithinAccount() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "label-one",
            messageID: "message-one",
            labels: ["INBOX", "Label_1"]
        ))
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "label-ten",
            messageID: "message-ten",
            labels: ["INBOX", "Label_10"]
        ))

        #expect(try controller.threadProjection(accountID: "acct-1", labelID: "Label_1")
            .map(\.id) == ["label-one"])
        #expect(try controller.threadProjection(accountID: "other", labelID: "Label_1").isEmpty)
    }

    @Test func upsertSyncedThreadPrunesMissingMessagesForThatThreadOnly() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX"]))
        try controller.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-2", labels: ["INBOX"]))

        let messages = try controller.messageProjection(accountID: "acct-1", threadID: "thread-1")
        #expect(messages.map(\.gmailMessageID) == ["msg-2"])
    }

    @Test func completeSnapshotRecomputesRelationshipAndMaterializedProjection() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "thread-projection",
            messageID: "old-message",
            labels: ["INBOX"],
            senderEmail: "old@example.com"
        ))
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "thread-projection",
            messageID: "new-message",
            labels: ["INBOX"],
            senderEmail: "new@example.com"
        ))

        let context = controller.container.viewContext
        try context.performAndWait {
            context.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", "acct-1", "thread-projection")
            request.fetchLimit = 1
            let thread = try #require(context.fetch(request).first)
            #expect(thread.value(forKey: "projectionVersion") as? Int64
                == MailPersistenceController.threadProjectionVersion)
            #expect(thread.value(forKey: "latestSenderEmail") as? String == "new@example.com")
            #expect(thread.value(forKey: "latestGmailMessageID") as? String == "new-message")
            #expect(thread.value(forKey: "messageCount") as? Int64 == 1)
            #expect(thread.value(forKey: "participantNames") as? String == #"["Ada Lovelace"]"#)
            #expect((thread.value(forKey: "messages") as? Set<NSManagedObject>)?.count == 1)
            #expect(thread.value(forKey: "attachmentNames") as? String == #"["chart.png"]"#)
        }
        #expect(try controller.searchThreadProjection(accountID: "acct-1", query: "old@example.com", limit: 1).isEmpty)
        #expect(try controller.searchThreadProjection(accountID: "acct-1", query: "new@example.com", limit: 1).map(\.id) == ["thread-projection"])
    }

    @Test func localSentMessageRecomputesMaterializedProjection() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "thread-sent",
            messageID: "received",
            labels: ["INBOX"],
            senderEmail: "received@example.com"
        ))
        try controller.insertLocalSentMessage(
            accountID: "acct-1",
            result: SentMessageResult(
                gmailMessageID: "sent",
                threadID: "thread-sent",
                date: Date(timeIntervalSince1970: 1_800_000_000),
                senderEmail: "me@example.com",
                bodyHTML: "<p>Sent</p>",
                subject: "Chart",
                rfcMessageID: "<sent@example.com>"
            ),
            recipients: [
                MessageRecipient(name: "Ada", email: "ada@example.com", kind: "to"),
            ],
            references: []
        )

        let context = controller.container.viewContext
        try context.performAndWait {
            context.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", "acct-1", "thread-sent")
            request.fetchLimit = 1
            let thread = try #require(context.fetch(request).first)
            #expect(thread.value(forKey: "latestSenderEmail") as? String == "me@example.com")
            #expect(thread.value(forKey: "latestGmailMessageID") as? String == "sent")
            #expect(thread.value(forKey: "messageCount") as? Int64 == 2)
            #expect(thread.value(forKey: "participantNames") as? String
                == #"["Ada Lovelace","me"]"#)
            #expect((thread.value(forKey: "messages") as? Set<NSManagedObject>)?.count == 2)
        }
        let projection = try #require(
            try controller.threadProjection(accountID: "acct-1", threadID: "thread-sent")
        )
        #expect(projection.participantNames == ["Ada Lovelace", "me"])
        let contacts = try controller.contacts(accountID: "acct-1", query: "ada", limit: 20)
        #expect(contacts.contains(Contact(email: "ada@example.com", name: "Ada")))
    }

    @Test func upsertSyncedThreadRetainsSourceAndStoresSanitizedHTMLSeparately() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let rawHTML = #"<div><script>alert('x')</script><p>Safe</p></div>"#
        let sanitizedHTML = MailHTMLSanitizer.sanitize(rawHTML)
        let snapshot = makeSyncSnapshot(
            threadID: "thread-unsafe",
            messageID: "msg-unsafe",
            labels: ["INBOX"],
            bodyHTML: rawHTML,
            sanitizedHTML: sanitizedHTML
        )

        try controller.upsertSyncedThread(snapshot)

        let storedBodyHTML = try fetchMessageContentValue(
            controller: controller,
            accountID: "acct-1",
            gmailMessageID: "msg-unsafe",
            key: "bodyHTML"
        )
        let storedSanitizedHTML = try fetchMessageContentValue(
            controller: controller,
            accountID: "acct-1",
            gmailMessageID: "msg-unsafe",
            key: "sanitizedHTML"
        )

        #expect(storedBodyHTML == rawHTML)
        #expect(storedSanitizedHTML == sanitizedHTML)
        #expect(try fetchMessageContentInt64(
            controller: controller,
            accountID: "acct-1",
            gmailMessageID: "msg-unsafe",
            key: "sourceRevision"
        ) == MailHTMLSanitizer.sourceRevision)
    }

    @Test func metadataUpsertPreservesHydratedBodyAndMarksNewRowsForLazyHydration() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "hydrated",
            messageID: "hydrated-message",
            labels: ["INBOX"],
            sanitizedHTML: "<p>Keep me</p>"
        ))

        try controller.upsertSyncedThreads([
            makeSyncSnapshot(
                threadID: "hydrated",
                messageID: "hydrated-message",
                labels: ["INBOX", "UNREAD"],
                bodyHTML: "",
                sanitizedHTML: "",
                contentHydrated: false
            ),
            makeSyncSnapshot(
                threadID: "metadata-only",
                messageID: "metadata-message",
                labels: ["INBOX"],
                bodyHTML: "",
                sanitizedHTML: "",
                contentHydrated: false
            ),
        ])

        #expect(try fetchMessageContentValue(
            controller: controller,
            accountID: "acct-1",
            gmailMessageID: "hydrated-message",
            key: "sanitizedHTML"
        ) == "<p>Keep me</p>")
        #expect(try controller.threadRequiresContentHydration(
            accountID: "acct-1",
            threadID: "hydrated"
        ) == false)
        #expect(try controller.threadRequiresContentHydration(
            accountID: "acct-1",
            threadID: "metadata-only"
        ) == true)
    }

    @Test func legacySanitizedBodyRemainsLocalWhileRequiringSourceRefresh() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(
            threadID: "legacy",
            messageID: "legacy-message",
            labels: ["INBOX"],
            bodyHTML: "<p>Legacy safe fallback</p>",
            sanitizedHTML: "<p>Legacy safe fallback</p>"
        ))
        try setMessageContentInt64(
            controller: controller,
            accountID: "acct-1",
            gmailMessageID: "legacy-message",
            key: "sourceRevision",
            value: 0
        )

        #expect(try controller.threadHasCompleteLocalContent(
            accountID: "acct-1",
            threadID: "legacy"
        ))
        #expect(try controller.threadRequiresContentHydration(
            accountID: "acct-1",
            threadID: "legacy"
        ))
        #expect(try controller.messageProjection(
            accountID: "acct-1",
            threadID: "legacy"
        ).first?.bodyHTML.contains("Legacy safe fallback") == true)
    }

    @Test func inboxProjectionExcludesSnoozedThreads() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-snoozed", messageID: "msg-snoozed", labels: ["INBOX"]))
        try setThreadSnoozedUntil(
            controller: controller,
            accountID: "acct-1",
            threadID: "thread-snoozed",
            snoozedUntil: Date(timeIntervalSince1970: 1_800_000_000)
        )

        let inbox = try controller.threadProjection(accountID: "acct-1", mailbox: .inbox)
        let snoozed = try controller.threadProjection(accountID: "acct-1", mailbox: .snoozed)

        #expect(inbox.map(\.id).contains("thread-snoozed") == false)
        #expect(snoozed.map(\.id) == ["thread-snoozed"])
    }
}

private func makeSyncSnapshot(
    threadID: String,
    messageID: String,
    labels: [String],
    bodyHTML: String = "<p>Inline chart</p>",
    sanitizedHTML: String = "<p>Inline chart</p>",
    senderEmail: String = "ada@example.com",
    calendarInvite: ICSInvite? = nil,
    contentHydrated: Bool = true
) -> MailSyncThreadSnapshot {
    let timestamp = Date(timeIntervalSince1970: 1_718_114_400)
    return MailSyncThreadSnapshot(
        accountID: "acct-1",
        threadID: threadID,
        historyID: "history-\(threadID)",
        subject: "Chart",
        snippet: "Inline chart",
        labels: labels,
        categories: ["Priority"],
        unread: labels.contains("UNREAD"),
        starred: labels.contains("STARRED"),
        archived: !labels.contains("INBOX") && !labels.contains("SENT") && !labels.contains("DRAFT"),
        lastMessageAt: timestamp,
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: messageID,
                threadID: threadID,
                rfcMessageID: "<\(messageID)@example.test>",
                inReplyTo: nil,
                references: [],
                senderName: "Ada Lovelace",
                senderEmail: senderEmail,
                recipients: [
                    MessageRecipient(name: "Grace Hopper", email: "grace@example.com", kind: "to")
                ],
                date: timestamp,
                subject: "Chart",
                bodyPreview: "Inline chart",
                bodyHTML: bodyHTML,
                bodyText: "Inline chart",
                sanitizedHTML: sanitizedHTML,
                calendarInvite: calendarInvite,
                labels: labels,
                contentHydrated: contentHydrated
            ),
        ],
        attachments: [
            MailSyncAttachmentSnapshot(
                gmailMessageID: messageID,
                attachmentID: "att-\(messageID)",
                filename: "chart.png",
                mimeType: "image/png",
                sizeBytes: 512,
                contentID: "chart-1@example.test",
                inline: true
            ),
        ]
    )
}

private func fetchMessageContentValue(
    controller: MailPersistenceController,
    accountID: String,
    gmailMessageID: String,
    key: String
) throws -> String? {
    let context = controller.container.viewContext
    return try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        request.fetchLimit = 1
        return try context.fetch(request).first?.value(forKey: key) as? String
    }
}

private func fetchMessageContentInt64(
    controller: MailPersistenceController,
    accountID: String,
    gmailMessageID: String,
    key: String
) throws -> Int64? {
    let context = controller.container.viewContext
    return try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        request.fetchLimit = 1
        return try context.fetch(request).first?.value(forKey: key) as? Int64
    }
}

private func setMessageContentInt64(
    controller: MailPersistenceController,
    accountID: String,
    gmailMessageID: String,
    key: String,
    value: Int64
) throws {
    let context = controller.newBackgroundContext()
    var capturedError: Error?
    context.performAndWait {
        do {
            let request = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID == %@",
                accountID,
                gmailMessageID
            )
            request.fetchLimit = 1
            let content = try #require(context.fetch(request).first)
            content.setValue(value, forKey: key)
            try context.save()
        } catch {
            capturedError = error
        }
    }
    if let capturedError { throw capturedError }
}

private func setThreadSnoozedUntil(
    controller: MailPersistenceController,
    accountID: String,
    threadID: String,
    snoozedUntil: Date
) throws {
    let context = controller.newBackgroundContext()
    var capturedError: Error?
    context.performAndWait {
        do {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            let thread = try #require(try context.fetch(request).first)
            thread.setValue(snoozedUntil, forKey: "snoozedUntil")
            try context.save()
        } catch {
            capturedError = error
        }
    }
    if let capturedError {
        throw capturedError
    }
}
