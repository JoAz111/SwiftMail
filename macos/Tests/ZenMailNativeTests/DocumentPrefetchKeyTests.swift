// SPDX-License-Identifier: MIT
//
// This file contains executable tests for reading-pane document prefetch. A prefetched document is only useful if the reading pane later asks the render cache for the exact same asset key and input; any drift means the warm render is wasted and the open pays full render cost.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Document prefetch matches the reading pane")
struct DocumentPrefetchKeyTests {
    @Test(arguments: [false, true])
    func prefetchedRequestEqualsReadingPaneRequestWithAttachmentsAndDraft(darkMode: Bool) throws {
        let delivered = MailMessage(
            id: "delivered",
            threadID: "thread",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Invoice",
            timestamp: 1_774_500_000,
            bodyHTML: #"<p>See attached <img src="cid:logo"></p>"#,
            bodyText: "See attached"
        )
        var draft = MailMessage(
            id: "draft",
            threadID: "thread",
            senderName: "Me",
            senderEmail: "me@example.com",
            subject: "Re: Invoice",
            timestamp: 1_774_500_100,
            bodyHTML: "<p>Unsent reply</p>",
            bodyText: "Unsent reply"
        )
        draft.isDraft = true
        let messages = [delivered, draft]
        let attachments: [MailMessage.ID: [MessageAttachment]] = [
            delivered.id: [
                MessageAttachment(
                    id: "pdf",
                    messageID: delivered.id,
                    filename: "invoice.pdf",
                    mimeType: "application/pdf",
                    sizeBytes: 2_048
                ),
                MessageAttachment(
                    id: "logo",
                    messageID: delivered.id,
                    filename: "logo.png",
                    mimeType: "image/png",
                    sizeBytes: 512,
                    contentID: "logo",
                    inline: true
                ),
            ],
        ]

        let (prefetchInput, prefetchKey) = try #require(MailStore.prefetchedDocumentRequest(
            accountID: "account",
            threadID: "thread",
            messages: messages,
            attachmentsByMessageID: attachments,
            darkMode: darkMode,
            currentUserEmail: "me@example.com"
        ))

        // Exactly how ReadingPaneView builds its request for the same thread.
        let pane = ReadingPaneRenderMetadata.make(
            threadID: "thread",
            revision: 1,
            accountID: "account",
            messages: messages,
            fallbackHTML: "",
            attachmentsByMessageID: attachments
        )
        let paneKey = try #require(pane.documentAssetKey(remoteImages: true, darkMode: darkMode))
        let paneInput = pane.documentRenderInput(
            remoteImages: true,
            darkMode: darkMode,
            currentUserEmail: "me@example.com"
        )

        #expect(prefetchKey == paneKey)
        #expect(prefetchInput == paneInput)
        #expect(!prefetchKey.attachmentKeys.isEmpty)
        #expect(!prefetchInput.messages.contains { $0.isDraft })
    }
}
