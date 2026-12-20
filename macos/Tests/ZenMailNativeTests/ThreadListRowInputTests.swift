// SPDX-License-Identifier: MIT
//
// This file contains executable tests for thread-list row inputs. Rows are Equatable views
// over these values, so a j/k selection move or a bulk-selection change must alter only the
// inputs of the rows whose pixels change; every other row keeps equal inputs and skips `body`.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Thread list row inputs")
struct ThreadListRowInputTests {
    private let rows: [ThreadListRowPresentation] = (0..<5).map { index in
        ThreadListRowPresentation(thread: MailThread(
            id: "t\(index)",
            sender: "Sender \(index)",
            senderEmail: "s\(index)@example.com",
            subject: "Subject \(index)",
            snippet: "Snippet",
            dateLabel: "Today",
            categories: [],
            avatarText: "S",
            isUnread: false,
            bodyPreview: "",
            bodyHTML: ""
        ))
    }

    private func inputs(
        selected: MailThread.ID?,
        bulk: Set<MailThread.ID> = []
    ) -> [MailThread.ID: ThreadListRowInput] {
        Dictionary(uniqueKeysWithValues: rows.map { row in
            (row.id, ThreadListRowInput(
                presentation: row,
                sectionRows: rows,
                selectedThreadID: selected,
                bulkSelectedThreadIDs: bulk,
                replyDraft: nil,
                mailbox: .inbox,
                allowsInboxTriage: true
            ))
        })
    }

    private func changedRows(
        _ before: [MailThread.ID: ThreadListRowInput],
        _ after: [MailThread.ID: ThreadListRowInput]
    ) -> Set<MailThread.ID> {
        Set(before.keys.filter { before[$0] != after[$0] })
    }

    @Test func movingSelectionChangesOnlyTheOldAndNewSelectedRows() {
        let before = inputs(selected: "t1")
        let after = inputs(selected: "t2")

        #expect(changedRows(before, after) == ["t1", "t2"])
        #expect(before["t1"]?.isSelected == true)
        #expect(after["t2"]?.isSelected == true)
        #expect(after["t1"]?.isSelected == false)
    }

    @Test func selectingFromNothingChangesOnlyTheNewRow() {
        #expect(changedRows(inputs(selected: nil), inputs(selected: "t0")) == ["t0"])
    }

    @Test func extendingABulkSelectionChangesOnlyTheJoinedBlock() {
        // t1 alone is isolated; adding t2 makes t1 the block top and t2 its
        // bottom. t0, t3, t4 render identically and must keep equal inputs.
        let before = inputs(selected: nil, bulk: ["t1"])
        let after = inputs(selected: nil, bulk: ["t1", "t2"])

        #expect(changedRows(before, after) == ["t1", "t2"])
        #expect(before["t1"]?.bulkSelectionPosition == .isolated)
        #expect(after["t1"]?.bulkSelectionPosition == .top)
        #expect(after["t2"]?.bulkSelectionPosition == .bottom)
    }

    @Test func bulkBlockPositionsFollowNeighbours() {
        let block = inputs(selected: nil, bulk: ["t1", "t2", "t3"])

        #expect(block["t0"]?.bulkSelectionPosition == nil)
        #expect(block["t1"]?.bulkSelectionPosition == .top)
        #expect(block["t2"]?.bulkSelectionPosition == .middle)
        #expect(block["t3"]?.bulkSelectionPosition == .bottom)
        #expect(block["t4"]?.bulkSelectionPosition == nil)
    }
}
