// SPDX-License-Identifier: MIT

import Testing
@testable import SwiftMail

@MainActor
@Test func selectingUserLabelLoadsItsSmartViewAndMailboxSelectionExitsIt() async throws {
    let store = MailStore(engine: PreviewSwiftMailEngine(), operations: UIRecordingExecutor())
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.loadLabels()
    let label = try #require(store.userLabels.first { $0.id == "Label_Projects" })
    #expect(try await PreviewSwiftMailEngine().threads(labelID: label.id, accountID: "preview").count == 1)

    await store.selectUserLabel(label)

    #expect(store.selectedUserLabelID == label.id)
    #expect(store.mailbox == .allMail)
    #expect(store.threads.count == 1)
    #expect(store.threads.first?.labelIDs == [label.id])
    store.selectMailbox(.sent)
    #expect(store.selectedUserLabelID == nil)
}

@MainActor
@Test func removingTheActiveSmartLabelDropsItsThreadOptimistically() async throws {
    let executor = UIRecordingExecutor()
    let store = MailStore(engine: PreviewSwiftMailEngine(), operations: executor)
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.loadLabels()
    let label = try #require(store.userLabels.first { $0.id == "Label_Projects" })
    await store.selectUserLabel(label)
    let threadID = try #require(store.threads.first?.id)

    let task = store.setLabel(label, applied: false, threadID: threadID)

    #expect(store.threads.isEmpty)
    #expect(await task.value)
}

@MainActor
@Test func failedActiveSmartLabelRemovalRestoresItsExactRow() async throws {
    let failure = MailOperationFailure(code: .executionFailed, reason: "offline", field: nil)
    let store = MailStore(
        engine: PreviewSwiftMailEngine(),
        operations: StaticOutcomeUIExecutor(outcome: .failure(failure))
    )
    store.handleActiveAccountChange(id: "preview", email: "demo@swiftmail.example")
    await store.loadLabels()
    let label = try #require(store.userLabels.first { $0.id == "Label_Projects" })
    await store.selectUserLabel(label)
    let threadID = try #require(store.threads.first?.id)

    let task = store.setLabel(label, applied: false, threadID: threadID)

    #expect(store.threads.isEmpty)
    #expect(await task.value == false)
    #expect(store.threads.map(\.id) == [threadID])
    #expect(store.threads.first?.labelIDs == [label.id])
}
