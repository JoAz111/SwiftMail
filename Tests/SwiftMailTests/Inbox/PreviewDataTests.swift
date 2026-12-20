// SPDX-License-Identifier: MIT

import Foundation
import SwiftSoup
import Testing
@testable import SwiftMail

#if DEBUG
private func decodedAuthorStylesheets(in html: String) throws -> [String] {
    let document = try SwiftSoup.parseBodyFragment(html)
    var stylesheets: [String] = []
    for element in try document
        .select("[\(MailHTMLSanitizer.authorStylesheetsAttribute)]")
        .array() {
        let payload = try element.attr(MailHTMLSanitizer.authorStylesheetsAttribute)
        guard let data = Data(base64Encoded: payload) else { continue }
        stylesheets.append(contentsOf: try JSONDecoder().decode([String].self, from: data))
    }
    return stylesheets
}

private final class PreviewEventProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [EngineEvent] = []

    func append(_ event: EngineEvent) {
        lock.lock()
        recorded.append(event)
        lock.unlock()
    }

    var events: [EngineEvent] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

@Suite("Screenshot-safe preview data")
struct PreviewDataTests {
    @Test("HTML Lab fixtures cover complex local email rendering without network assets")
    func htmlLabCoversComplexEmailShapes() throws {
        #expect(PreviewData.htmlStressThreadIDs == [
            "html-newsletter",
            "html-receipt",
            "html-dashboard",
            "html-international",
            "html-quote-chain",
            "html-layout-stress",
        ])
        #expect(
            Array(PreviewData.threads.prefix(PreviewData.htmlStressThreads.count))
                == PreviewData.htmlStressThreads
        )

        let combinedHTML = PreviewData.htmlStressThreads.map(\.bodyHTML).joined(separator: "\n")
        let combinedCSS = try PreviewData.htmlStressThreads
            .flatMap { try decodedAuthorStylesheets(in: $0.bodyHTML) }
            .joined(separator: "\n")
        for requiredHTMLFeature in [
            "<table",
            "dir=\"rtl\"",
            "class=\"gmail_quote\"",
            "data:image/png;base64,",
            MailHTMLSanitizer.authorStylesheetsAttribute,
        ] {
            #expect(
                combinedHTML.contains(requiredHTMLFeature),
                "Missing sanitized HTML Lab feature: \(requiredHTMLFeature)"
            )
        }
        for requiredCSSFeature in [
            "@media (max-width:",
            "@media (prefers-color-scheme:dark)",
            "display:grid",
            "display:flex",
            "font-size:clamp(",
            "--ink:",
            "overflow-wrap:anywhere",
        ] {
            #expect(combinedCSS.contains(requiredCSSFeature), "Missing HTML Lab CSS: \(requiredCSSFeature)")
        }
        #expect(!combinedHTML.localizedCaseInsensitiveContains("<script"))
        #expect(!combinedHTML.localizedCaseInsensitiveContains("<iframe"))
        #expect(!combinedHTML.localizedCaseInsensitiveContains("src=\"http"))
    }

    @Test("The quote-chain fixture is a real multi-author conversation")
    func quoteChainExercisesConversationAndRichReplyHistory() {
        let messages = PreviewData.messages(for: "html-quote-chain")
        #expect(messages.map(\.id) == [
            "html-quote-chain-1",
            "html-quote-chain-2",
            "html-quote-chain-3",
            "html-quote-chain-4",
        ])
        #expect(messages.map(\.timestamp) == messages.map(\.timestamp).sorted())
        #expect(messages.map(\.senderName) == ["Rowan Ellis", "Demo User", "Mina Park", "Rowan Ellis"])
        #expect(messages[0].bodyHTML.contains("<table"))
        #expect(messages[1].bodyHTML.contains("class=\"gmail_quote\""))
        #expect(messages[2].bodyHTML.contains("class=\"gmail_quote\""))
        #expect(messages[3].bodyHTML.contains("id=\"divRplyFwdMsg\""))
        #expect(messages[3].recipients.contains { $0.kind == "cc" })
        #expect(PreviewData.thread(id: "html-quote-chain")?.messageCount == messages.count)
        #expect(PreviewData.thread(id: "html-quote-chain")?.participantNames == [
            "Rowan Ellis", "me", "Mina Park",
        ])
    }

    @Test("The preview inbox has production-scale volume and a long multi-person thread")
    func previewInboxExercisesLongConversationVolume() throws {
        #expect(PreviewData.threads.count == 49)
        #expect(PreviewData.threads.filter(\.isUnread).count >= 12)
        #expect(PreviewData.threads.filter { $0.messageCount > 1 }.count >= 8)

        let thread = try #require(
            PreviewData.thread(id: PreviewData.conversationStressThreadID)
        )
        let messages = PreviewData.messages(for: thread.id)
        #expect(messages.count == 36)
        #expect(thread.messageCount == messages.count)
        #expect(messages.map(\.timestamp) == messages.map(\.timestamp).sorted())
        #expect(Set(messages.compactMap(\.senderEmail)).count == 8)
        #expect(Set(messages.compactMap(\.senderName)).count == 8)
        #expect(thread.participantNames == [
            "Maya", "me", "Jonah", "Priya", "Sophie", "Clara", "Sarah", "Daniel",
        ])

        let combinedHTML = messages.map(\.bodyHTML).joined(separator: "\n")
        let combinedCSS = try messages
            .flatMap { try decodedAuthorStylesheets(in: $0.bodyHTML) }
            .joined(separator: "\n")
        for feature in [
            "<table",
            "class=\"gmail_quote\"",
            "id=\"divRplyFwdMsg\"",
            "dir=\"rtl\"",
            "<pre",
            "data:image/png;base64,",
        ] {
            #expect(combinedHTML.contains(feature), "Missing long-thread feature: \(feature)")
        }
        #expect(combinedCSS.contains("display:grid"))
        #expect(combinedCSS.contains("@media (prefers-color-scheme:dark)"))
    }

    @Test("Files are spread across the long thread and remain safely downloadable")
    func previewConversationAttachmentsAreInspectable() async throws {
        let messages = PreviewData.messages(for: PreviewData.conversationStressThreadID)
        let attachmentsByMessage = Dictionary(uniqueKeysWithValues: messages.map {
            ($0.id, PreviewData.attachments(for: $0.id))
        })
        let attachments = attachmentsByMessage.values.flatMap { $0 }

        #expect(attachments.count == 15)
        #expect(attachmentsByMessage.filter { !$0.value.isEmpty }.count >= 12)
        #expect(Set(attachments.map(\.mimeType)).count >= 10)
        #expect(Set(attachments.map(\.filename)).count == attachments.count)
        #expect(
            Set(PreviewData.thread(id: PreviewData.conversationStressThreadID)?.attachmentNames ?? [])
                == Set(attachments.map(\.filename))
        )

        let runtime = try EngineSelection.makeRuntime(
            environment: ["SWIFTMAIL_ENGINE": "preview"],
            isDebug: true
        )
        let snapshot = try await runtime.engine.readingPane(
            threadID: PreviewData.conversationStressThreadID
        )
        #expect(snapshot.messages.count == 36)
        #expect(snapshot.attachmentsByMessageID.values.flatMap { $0 }.count == 15)

        let attachment = try #require(attachments.first)
        let bytes = try await runtime.engine.attachmentData(
            messageID: attachment.messageID,
            attachmentID: attachment.id,
            accountID: "preview"
        )
        #expect(!bytes.isEmpty)

        let path = try await runtime.engine.downloadAttachment(
            messageID: attachment.messageID,
            attachmentID: attachment.id,
            filename: attachment.filename,
            accountID: "preview"
        )
        #expect(path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(!path.contains("/Downloads/"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes)
    }

    @Test("Long-thread participants resolve to distinct local portraits")
    func longConversationUsesFixturePortraits() throws {
        let portraitEmails = [
            "maya@northstar.example",
            "jonah@fieldwork.example",
            "priya@raman.example",
            "sophie@atelier-lune.example",
            "clara@silva.example",
            "sarah@chen.example",
            "daniel@brooks.example",
        ]
        let portraits = try portraitEmails.map {
            try #require(PreviewAvatarFactory.dataURI(email: $0))
        }
        #expect(Set(portraits).count == portraitEmails.count)
        #expect(portraits.allSatisfy { AvatarImageDecoder.thumbnail(from: $0) != nil })
    }

    @Test("The hero inbox is dense, varied, and routes every visible avatar correctly")
    func heroInboxSupportsAFullProductScreenshot() throws {
        #expect(PreviewData.threads.count >= 24)
        #expect(PreviewData.threads.filter(\.isUnread).count >= 6)
        #expect(PreviewData.threads.contains { !$0.attachmentNames.isEmpty })

        let visibleRows = PreviewData.threads
            .filter { $0.id.hasPrefix("hero-") }
            .prefix(12)
        let visibleDomains = Set(visibleRows.compactMap { thread in
            thread.senderEmail.split(separator: "@", maxSplits: 1).last.map(String.init)
        })
        #expect(visibleDomains.count == visibleRows.count)

        for thread in visibleRows {
            if let uri = PreviewAvatarFactory.dataURI(email: thread.senderEmail) {
                #expect(DataURI.decode(uri)?.isEmpty == false)
                #expect(AvatarImageDecoder.thumbnail(from: uri) != nil)
            } else {
                #expect(DomainAvatarService.candidate(
                    email: thread.senderEmail,
                    senderName: thread.sender
                ) != nil)
            }
        }
    }

    @Test("People use distinct photos while businesses fall through to real favicons")
    func previewSeparatesPhotographicContactsFromCompanyFavicons() throws {
        let personEmails = [
            "maya@northstar.example",
            "jonah@fieldwork.example",
            "priya@raman.example",
            "sophie@atelier-lune.example",
            "clara@silva.example",
            "sarah@chen.example",
            "daniel@brooks.example",
        ]
        let portraits = try personEmails.map {
            try #require(PreviewAvatarFactory.dataURI(email: $0))
        }

        #expect(Set(portraits).count == personEmails.count)
        #expect(
            PreviewData.threads
                .filter { $0.id.hasPrefix("hero-") }
                .prefix(12)
                .contains { $0.sender == "Daniel Brooks" }
        )
        #expect(PreviewAvatarFactory.dataURI(email: "notifications@linear.app") == nil)
        #expect(DomainAvatarService.candidate(
            email: "notifications@linear.app",
            senderName: "Linear"
        )?.domain == "linear.app")
    }

    @Test("The production send facade creates a rendered Sent message in the shared preview mailbox")
    func previewComposeSendCreatesInspectableSentMail() async throws {
        let runtime = try EngineSelection.makeRuntime(
            environment: ["SWIFTMAIL_ENGINE": "preview"],
            isDebug: true
        )
        let identity = try #require(try await runtime.engine.identities().first)
        let attachmentBytes = Data("preview attachment".utf8)
        let attachment = try await runtime.engine.stageOutgoingAttachment(
            data: attachmentBytes,
            filename: "../mock-report.html",
            mimeType: "text/html",
            accountID: "preview",
            draftID: "compose:mock-send"
        )
        let bodyHTML = """
        <style>.sent-card { color: #234; }</style>
        <div class="sent-card">
          <h1>Rendered mock send</h1>
          <p><strong>Rich HTML survives.</strong></p>
          \(identity.signatureHTML)
          <script>window.bad = true</script>
        </div>
        """
        let email = OutgoingEmail(
            to: ["alex@example.com"],
            cc: ["maya@example.com"],
            bcc: ["audit@example.com"],
            subject: "Mock send · rich HTML",
            bodyHTML: bodyHTML,
            fromIdentity: identity,
            draftID: "compose:mock-send",
            attachments: [attachment]
        )
        let probe = PreviewEventProbe()
        runtime.engine.observeEvents { probe.append($0) }

        let envelope = await runtime.uiOperations.executeDirectUserSend(
            SendMailInput(schemaVersion: 1, email: email, delaySeconds: 0),
            accountID: "preview",
            requestID: UUID()
        )

        guard case .success(_, let output) = envelope.outcome,
              case .send(_, _, let pending) = output else {
            Issue.record("Preview compose must return the production send output")
            return
        }
        #expect(!pending)

        let sent = try await runtime.engine.threads(in: .sent)
        let thread = try #require(sent.first)
        #expect(thread.id == "preview-sent-1")
        #expect(thread.subject == email.subject)
        #expect(thread.labelIDs == ["SENT"])
        #expect(thread.attachmentNames == ["mock-report.html"])

        let message = try #require(
            try await runtime.engine.messages(threadID: thread.id).last
        )
        #expect(message.bodyHTML == MailHTMLSanitizer.sanitize(bodyHTML))
        #expect(message.bodyHTML.contains("Rendered mock send"))
        #expect(message.bodyHTML.contains("SwiftMail preview"))
        #expect(!message.bodyHTML.localizedCaseInsensitiveContains("<script"))
        #expect(message.recipients.map(\.kind) == ["to", "cc", "bcc"])

        let delivered = try #require(
            try await runtime.engine.attachments(
                messageID: message.id,
                accountID: "preview"
            ).first
        )
        #expect(delivered.filename == "mock-report.html")
        #expect(try await runtime.engine.attachmentData(
            messageID: message.id,
            attachmentID: delivered.id,
            accountID: "preview"
        ) == attachmentBytes)
        #expect(probe.events == [
            EngineEvent(
                kind: .emailUpdated,
                accountID: "preview",
                threadID: thread.id,
                newCount: nil,
                sourceActionID: "preview-send-action-1"
            )
        ])
    }

    @Test("A preview reply appends its rich quote to the existing conversation and Sent")
    func previewReplyAppendsToConversation() async throws {
        let runtime = try EngineSelection.makeRuntime(
            environment: ["SWIFTMAIL_ENGINE": "preview"],
            isDebug: true
        )
        let initialMessages = try await runtime.engine.messages(threadID: "html-quote-chain")
        let initialThread = try #require(
            try await runtime.engine.thread(id: "html-quote-chain", accountID: "preview")
        )
        let bodyHTML = """
        <p><strong>Sent from the inline editor.</strong></p>
        <div class="gmail_quote">
          <blockquote type="cite"><table><tr><td>Quoted HTML table</td></tr></table></blockquote>
        </div>
        """
        let email = OutgoingEmail(
            to: ["rowan@html-lab.test"],
            cc: ["mina@html-lab.test"],
            subject: "Re: HTML Lab · Deep quoted conversation",
            bodyHTML: bodyHTML,
            fromIdentity: try await runtime.engine.identities().first,
            replyToRFCMessageID: initialMessages.last?.rfcMessageID,
            threadID: "html-quote-chain",
            draftID: "reply:html-quote-chain"
        )

        _ = await runtime.uiOperations.executeDirectUserSend(
            SendMailInput(schemaVersion: 1, email: email, delaySeconds: 0),
            accountID: "preview",
            requestID: UUID()
        )

        let messages = try await runtime.engine.messages(threadID: "html-quote-chain")
        #expect(messages.count == 5)
        #expect(Array(messages.prefix(4)) == initialMessages)
        #expect(messages.last?.bodyHTML.contains("class=\"gmail_quote\"") == true)
        #expect(messages.last?.bodyHTML.contains("<table") == true)
        #expect(messages.last?.inReplyTo == initialMessages.last?.rfcMessageID)

        let updated = try #require(
            try await runtime.engine.thread(id: "html-quote-chain", accountID: "preview")
        )
        #expect(updated.messageCount == 5)
        #expect(updated.participantNames == ["Rowan Ellis", "me", "Mina Park"])
        #expect(Set(updated.labelIDs) == Set(initialThread.labelIDs + ["INBOX", "SENT"]))
        #expect(try await runtime.engine.threads(in: .sent).first?.id == "html-quote-chain")
    }

    @Test("Preview sends reject unavailable attachment bytes before changing the mailbox")
    func previewSendRejectsUnavailableAttachmentWithoutPartialCommit() async throws {
        let runtime = try EngineSelection.makeRuntime(
            environment: ["SWIFTMAIL_ENGINE": "preview"],
            isDebug: true
        )
        let initialSent = try await runtime.engine.threads(in: .sent)
        let probe = PreviewEventProbe()
        runtime.engine.observeEvents { probe.append($0) }
        let unavailable = OutgoingAttachment(
            id: "not-staged",
            filename: "missing.pdf",
            mimeType: "application/pdf",
            byteCount: 128
        )
        let rejected = OutgoingEmail(
            to: ["alex@example.com"],
            subject: "Must not partially send",
            bodyHTML: "<p>This message has unavailable attachment bytes.</p>",
            draftID: "compose:missing-attachment",
            attachments: [unavailable]
        )

        let rejectedEnvelope = await runtime.uiOperations.executeDirectUserSend(
            SendMailInput(schemaVersion: 1, email: rejected, delaySeconds: 0),
            accountID: "preview",
            requestID: UUID()
        )

        guard case .failure(let failure) = rejectedEnvelope.outcome else {
            Issue.record("Unavailable attachment bytes must fail the preview send")
            return
        }
        #expect(failure.code == .executionFailed)
        #expect(try await runtime.engine.threads(in: .sent) == initialSent)
        #expect(probe.events.isEmpty)

        let valid = OutgoingEmail(
            to: ["alex@example.com"],
            subject: "First successful mock send",
            bodyHTML: "<p>This one can be committed.</p>",
            draftID: "compose:first-valid-send"
        )
        _ = try await runtime.engine.send(valid, accountID: "preview")
        #expect(try await runtime.engine.threads(in: .sent).first?.id == "preview-sent-1")
    }

    @Test("A replied preview thread is newest after a cold mailbox read")
    func previewReplySortsInboxByUpdatedDate() async throws {
        let runtime = try EngineSelection.makeRuntime(
            environment: ["SWIFTMAIL_ENGINE": "preview"],
            isDebug: true
        )
        let target = try #require(PreviewData.threads.last)
        let email = OutgoingEmail(
            to: [target.senderEmail],
            subject: "Re: \(target.subject)",
            bodyHTML: "<p>This reply should move its conversation to the top.</p>",
            replyToRFCMessageID: "<\(target.id)@html-lab.test>",
            threadID: target.id,
            draftID: "reply:\(target.id)"
        )

        _ = try await runtime.engine.send(email, accountID: "preview")

        let inbox = try await runtime.engine.threads(in: .inbox)
        let inboxDates = inbox.map { $0.date ?? .distantPast }
        #expect(inbox.first?.id == target.id)
        #expect(inboxDates == inboxDates.sorted(by: >))
    }

    @Test("Undo Send cancels a pending preview message before it changes the mailbox")
    func previewUndoSendLeavesNoDeliveredMessage() async throws {
        let runtime = try EngineSelection.makeRuntime(
            environment: ["SWIFTMAIL_ENGINE": "preview"],
            isDebug: true
        )
        let email = OutgoingEmail(
            to: ["alex@example.com"],
            subject: "This send will be undone",
            bodyHTML: "<p>Still editable.</p>",
            draftID: "compose:undo-preview"
        )
        let sendEnvelope = await runtime.uiOperations.executeDirectUserSend(
            SendMailInput(schemaVersion: 1, email: email, delaySeconds: 30),
            accountID: "preview",
            requestID: UUID()
        )
        guard case .success(_, let sendOutput) = sendEnvelope.outcome,
              case .send(let actionID, _, let pending) = sendOutput else {
            Issue.record("Preview delayed send must return a cancellable action")
            return
        }
        #expect(pending)

        let undoEnvelope = await runtime.executor.execute(
            id: "undoSend",
            input: try JSONEncoder().encode(UndoSendInput(
                schemaVersion: 1,
                actionID: actionID
            )),
            context: MailOperationContext(
                accountID: "preview",
                requestID: UUID(),
                actor: .user,
                grantedScope: .draftWrite(accountID: "preview", draftIDs: [])
            )
        )
        guard case .success(_, let undoOutput) = undoEnvelope.outcome,
              case .undoSend(let disposition, let restoredEmail) = undoOutput else {
            Issue.record("Preview Undo Send must return the production undo output")
            return
        }
        #expect(disposition == .cancelled)
        #expect(restoredEmail == email)
        #expect(
            try await runtime.engine.threads(in: .sent)
                .contains { $0.subject == email.subject } == false
        )
    }
}
#endif
