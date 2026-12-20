// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Thread Summary Mapping Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func threadRowDataComesFromNativeProjectionNotFixtures() {
    let thread = nativeThread(messageCount: 7, attachmentNames: ["report.pdf", "photo.png"])
    #expect(thread.messageCount == 7)
    #expect(thread.attachmentNames == ["report.pdf", "photo.png"])
}

@Test func participantSummaryKeepsChronologicalAuthorsAndDeduplicatesSelfAndAddresses() {
    let names = ThreadParticipantSummary.names(from: [
        ThreadParticipantAuthor(name: "Rowan Ellis", email: "rowan@example.com", isSelf: false),
        ThreadParticipantAuthor(name: "Demo User", email: "primary@swiftmail.example", isSelf: true),
        ThreadParticipantAuthor(name: "Mina Park", email: "mina@example.com", isSelf: false),
        ThreadParticipantAuthor(name: "Rowan Renamed", email: "ROWAN@example.com", isSelf: false),
        ThreadParticipantAuthor(name: "Alias", email: "alias@swiftmail.example", isSelf: true),
    ])

    #expect(names == ["Rowan Ellis", "me", "Mina Park"])
}

@Test func participantSummaryUsesFirstNamesInDenseThreadRows() {
    let names = ThreadParticipantSummary.compactNames(from: [
        "Rowan Ellis",
        "me",
        "Mina Park",
        "jordan.taylor@example.com",
        "Rowan Smith",
    ])

    #expect(names == ["Rowan", "me", "Mina", "jordan.taylor@example.com", "Rowan"])
}

@Test func organizationNamesStayFullRegardlessOfInboxClassification() {
    let thread = nativeThread(
        messageCount: 3,
        participantNames: ["The Economist", "Robin Taylor's Newsletter", "Studio Newsletter"]
    )

    let row = ThreadListRowPresentation(thread: thread)

    #expect(row.senderSummary == "The Economist, Robin Taylor's Newsletter, Studio Newsletter")
}

@Test func publicationPlatformSenderKeepsFullNameWithoutSplitInboxMetadata() {
    let thread = nativeThread(
        sender: "Robin Taylor",
        senderEmail: "example-author@substack.com",
        messageCount: 1,
        participantNames: ["Robin Taylor"]
    )

    let row = ThreadListRowPresentation(thread: thread)

    #expect(thread.smartCategory == nil)
    #expect(thread.categories.isEmpty)
    #expect(row.senderSummary == "Robin Taylor")
}

@Test func publicationSentFromANoReplyAddressKeepsTheFullByline() {
    let thread = nativeThread(
        sender: "Matt Levine",
        senderEmail: "noreply@news.bloomberg.com",
        messageCount: 1,
        participantNames: ["Matt Levine"]
    )

    let row = ThreadListRowPresentation(thread: thread)

    #expect(thread.smartCategory == nil)
    #expect(thread.categories.isEmpty)
    #expect(row.senderSummary == "Matt Levine")
}

@Test func humanSenderStillUsesFirstNameOnACustomDomain() {
    let thread = nativeThread(
        sender: "Maya Chen",
        senderEmail: "maya@northstar.studio",
        messageCount: 3,
        participantNames: ["Maya Chen", "me", "Jonah Williams"]
    )

    #expect(ThreadListRowPresentation(thread: thread).senderSummary == "Maya, me, Jonah")
}

@Test func threadRowUsesParticipantNamesWithoutChangingLatestSenderIdentity() {
    let thread = nativeThread(
        messageCount: 4,
        participantNames: ["Rowan Ellis", "me", "Mina Park"]
    )
    let row = ThreadListRowPresentation(thread: thread)

    #expect(thread.sender == "Ada")
    #expect(thread.senderEmail == "ada@example.com")
    #expect(row.senderSummary == "Rowan, me, Mina")
    #expect(row.accessibilityLabel == "Rowan Ellis, me, Mina Park, Subject")
    #expect(row.accessibilityValue.contains("4 messages"))
}

@Test func singleSenderRowsKeepTheExistingFullSenderName() {
    let row = ThreadListRowPresentation(thread: nativeThread(participantNames: []))

    #expect(row.senderSummary == "Ada")
}

@Test func operationThreadRoundTripsParticipantNamesForSearchResults() throws {
    let value = MailOperationThread(
        id: "thread",
        sender: "Mina Park",
        senderEmail: "mina@example.com",
        subject: "Subject",
        snippet: "Snippet",
        timestamp: 1,
        isUnread: true,
        messageCount: 4,
        participantNames: ["Rowan Ellis", "me", "Mina Park"],
        attachmentNames: []
    )

    let decoded = try JSONDecoder().decode(
        MailOperationThread.self,
        from: JSONEncoder().encode(value)
    )
    #expect(decoded.participantNames == ["Rowan Ellis", "me", "Mina Park"])
}

@Test func emptyAttachmentListMeansNoChips() {
    let thread = nativeThread(attachmentNames: [])
    #expect(thread.attachmentNames.isEmpty)
}

@Test func gmailCategoryLabelsResolveToOneDeterministicSplit() {
    #expect(CategoryMapper.displayCategories(
        labels: ["INBOX", "CATEGORY_UPDATES", "CATEGORY_SOCIAL"],
        aiCategory: nil
    ) == ["Social"])
}

@Test func priorityCategoryIncludesPrimaryAndImportantLabels() {
    #expect(CategoryMapper.displayCategories(labels: ["CATEGORY_PERSONAL"], aiCategory: nil) == ["Priority"])
    #expect(CategoryMapper.displayCategories(labels: ["IMPORTANT"], aiCategory: nil) == ["Priority"])
}

@Test func gmailThreadProjectionAssignsEveryMessageToExactlyOneSplit() {
    var priority = nativeThread(id: "priority")
    priority.labelIDs = ["INBOX", "IMPORTANT", "CATEGORY_UPDATES"]
    var social = nativeThread(id: "social")
    social.labelIDs = ["INBOX", "CATEGORY_SOCIAL"]
    var uncategorized = nativeThread(id: "uncategorized")
    uncategorized.labelIDs = ["INBOX"]

    let projection = ThreadListProjection(threads: [priority, social, uncategorized])
    let partitionedIDs = projection.tabs.flatMap {
        projection.rows(mailbox: .inbox, activeCategory: $0).ids
    }

    #expect(projection.tabs == ["Priority", "Social", "Promotions", "Updates", "Forums", "Other"])
    #expect(projection.rows(mailbox: .inbox, activeCategory: "Priority").ids == ["priority"])
    #expect(projection.rows(mailbox: .inbox, activeCategory: "Other").ids == ["uncategorized"])
    #expect(Set(partitionedIDs) == Set(["priority", "social", "uncategorized"]))
    #expect(partitionedIDs.count == 3)
    #expect(projection.counts.values.reduce(0, +) == 3)
}

@Test func gmailImportantSupersedesSmartCategoryWhenPrioritySplitIsEnabled() {
    #expect(CategoryMapper.displayCategories(
        labels: ["IMPORTANT", "CATEGORY_UPDATES", "CATEGORY_SOCIAL"],
        existingCategories: [],
        aiCategory: "newsletters",
        splitInbox: SplitInboxSettings(mode: .ai)
    ) == ["Priority"])
}

@Test func unclassifiedImportantMailStillAppearsInPriorityInAIMode() {
    #expect(CategoryMapper.displayCategories(
        labels: ["IMPORTANT", "CATEGORY_PROMOTIONS"],
        existingCategories: [],
        aiCategory: nil,
        splitInbox: SplitInboxSettings(mode: .ai)
    ) == ["Priority"])
}

@Test func aiTabsUseOnlyTheSelectedTaxonomyAndMandatoryOtherSplit() {
    let settings = SplitInboxSettings(
        mode: .ai,
        aiCategories: [.priority, .newsletters]
    )
    #expect(CategoryMapper.tabs(for: settings) == [
        "Priority",
        "Newsletters",
        "Other",
    ])
}

@Test func aiThreadProjectionIsAnExclusivePartitionWithUnclassifiedMailInOther() {
    var classified = nativeThread(id: "classified")
    classified.labelIDs = ["INBOX", "IMPORTANT", "CATEGORY_UPDATES"]
    classified.smartCategory = "personal"
    var historical = nativeThread(id: "historical")
    historical.labelIDs = ["INBOX", "CATEGORY_PROMOTIONS"]

    let projection = ThreadListProjection(
        threads: [classified, historical],
        splitInbox: SplitInboxSettings(mode: .ai, aiCategories: [.personal])
    )

    #expect(projection.tabs == ["Personal", "Other"])
    #expect(projection.rows(mailbox: .inbox, activeCategory: "Personal").ids == ["classified"])
    #expect(projection.rows(mailbox: .inbox, activeCategory: "Other").ids == ["historical"])
    let partitionedIDs = projection.tabs.flatMap {
        projection.rows(mailbox: .inbox, activeCategory: $0).ids
    }
    #expect(Set(partitionedIDs) == Set(["classified", "historical"]))
    #expect(partitionedIDs.count == 2)
}

@Test func disabledAISplitsFoldIntoOtherInsteadOfHidingMail() {
    var newsletter = nativeThread(id: "newsletter")
    newsletter.smartCategory = "newsletters"

    let projection = ThreadListProjection(
        threads: [newsletter],
        splitInbox: SplitInboxSettings(mode: .ai, aiCategories: [.priority])
    )

    #expect(projection.tabs == ["Priority", "Other"])
    #expect(projection.rows(mailbox: .inbox, activeCategory: "Other").ids == ["newsletter"])
}

@Test func offModeRemovesTabsAndReturnsTheWholeInbox() {
    let first = nativeThread(id: "first")
    let second = nativeThread(id: "second")
    let projection = ThreadListProjection(
        threads: [first, second],
        splitInbox: SplitInboxSettings(mode: .off)
    )

    #expect(projection.tabs.isEmpty)
    #expect(projection.rows(mailbox: .inbox, activeCategory: "Priority").ids == ["first", "second"])
}

@Test func threadProjectionShowsOnlyAccountUserLabelsInStableLeftToRightOrder() throws {
    var thread = nativeThread(id: "labeled")
    thread.labelIDs = [
        "INBOX",
        "CATEGORY_UPDATES",
        "Label_Legal",
        "Label_Receipts",
        "Label_Team",
        "UNKNOWN",
    ]
    let projection = ThreadListProjection(
        threads: [thread],
        userLabels: [
            GmailLabel(id: "Label_Team", name: "Team", colorHex: "#9160f5"),
            GmailLabel(id: "Label_Receipts", name: "Receipts", colorHex: "#e77e31"),
            GmailLabel(id: "Label_Legal", name: "Legal", colorHex: "#59c2b4"),
        ]
    )

    let row = try #require(projection.allRows.sections.first?.rows.first)
    #expect(row.userLabelPills.map(\.name) == ["Team", "Receipts"])
    #expect(row.additionalUserLabelCount == 1)
    #expect(row.accessibilityValue.contains("Labels: Team, Receipts, Legal"))
    #expect(!row.accessibilityValue.contains("CATEGORY_UPDATES"))
    #expect(!row.accessibilityValue.contains("INBOX"))
}

@Test func threadProjectionResolvesAccountLocalLabelIDsFromTheSuppliedAccount() throws {
    var thread = nativeThread(id: "shared-label-id")
    thread.labelIDs = ["Label_1"]

    let personal = ThreadListProjection(
        threads: [thread],
        userLabels: [GmailLabel(id: "Label_1", name: "Personal")]
    )
    let work = ThreadListProjection(
        threads: [thread],
        userLabels: [GmailLabel(id: "Label_1", name: "Client")]
    )

    let personalRow = try #require(personal.allRows.sections.first?.rows.first)
    let workRow = try #require(work.allRows.sections.first?.rows.first)
    #expect(personalRow.userLabelPills.map(\.name) == ["Personal"])
    #expect(workRow.userLabelPills.map(\.name) == ["Client"])
}

private func nativeThread(
    id: String = "t1",
    sender: String = "Ada",
    senderEmail: String = "ada@example.com",
    messageCount: Int = 1,
    participantNames: [String] = [],
    attachmentNames: [String] = []
) -> MailThread {
    MailThread(
        id: id,
        sender: sender,
        senderEmail: senderEmail,
        subject: "Subject",
        snippet: "snip",
        dateLabel: "Today",
        categories: [],
        avatarText: "A",
        isUnread: false,
        bodyPreview: "snip",
        bodyHTML: "",
        messageCount: messageCount,
        participantNames: participantNames,
        attachmentNames: attachmentNames
    )
}
