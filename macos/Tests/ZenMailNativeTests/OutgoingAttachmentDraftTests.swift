// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Outgoing Attachment Draft Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct OutgoingAttachmentDraftTests {
    @Test func draftWireDecodesMissingAttachmentsAndOmitsEmptyArray() throws {
        let oldJSON = Data(#"{"schemaVersion":1,"draftID":"draft","mode":"compose","to":[],"cc":[],"bcc":[],"subject":"S","bodyHTML":"<p>B</p>"}"#.utf8)
        let decoded = try JSONDecoder().decode(DraftOperationInput.self, from: oldJSON)
        #expect(decoded.attachments.isEmpty)

        let reencoded = try JSONEncoder().encode(decoded)
        let object = try #require(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        #expect(object["attachments"] == nil)
    }

    @Test func draftPersistenceRoundTripsOnlyAttachmentManifests() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let manifest = OutgoingAttachment(
            id: "opaque-only",
            filename: "report.pdf",
            mimeType: "application/pdf",
            byteCount: 42
        )
        let request = DraftSaveRequest(
            draftID: "draft-with-file",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: [], cc: [], bcc: [],
            subject: "",
            bodyHTML: "",
            attachments: [manifest]
        )

        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        let restored = try #require(try persistence.draft(accountID: testAccount.id, draftID: request.draftID))

        #expect(restored.attachments == [manifest])
        let attribute = MailPersistenceController.makeModel().entitiesByName["Draft"]?.attributesByName["attachmentsJSON"]
        #expect(attribute?.isOptional == true)
    }
}
