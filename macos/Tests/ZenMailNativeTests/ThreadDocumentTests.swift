// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Thread Document Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

private func message(
    _ id: String,
    sender: String = "Ada",
    body: String = "<p>hello</p>",
    at t: Int64 = 1_780_000_000,
    subject: String = "",
    recipients: [MessageRecipient] = [
        MessageRecipient(name: "Me", email: "me@example.com", kind: "to")
    ],
    isDraft: Bool = false
) -> MailMessage {
    MailMessage(
        id: id, threadID: "t1", senderName: sender, senderEmail: "\(sender.lowercased())@example.com",
        subject: subject, timestamp: t, bodyHTML: body, bodyText: "hello there",
        recipients: recipients,
        isDraft: isDraft
    )
}

private func frameHTML(
    _ path: String,
    in document: EmailHTMLDocument.RenderedDocument
) -> String {
    if let html = document.frameDocuments[path] {
        return html
    }
    if let input = document.deferredFrameDocuments[path] {
        return String(decoding: input.renderedData(), as: UTF8.self)
    }
    return ""
}

// MARK: - Per-message cards

@Test func threadDocumentRendersOneCardPerMessageWithSenderHeaders() {
    let doc = EmailHTMLDocument.makeRendered(
        messages: [message("m1", sender: "Ada"), message("m2", sender: "Carl")]
    ).parentHTML

    #expect(doc.contains("zen-msg"))
    #expect(doc.components(separatedBy: "class=\"zen-msg-frame\"").count - 1 == 2)
    #expect(doc.contains("Ada"))
    #expect(doc.contains("Carl"))
    #expect(doc.contains("&lt;ada@example.com&gt;"))
    #expect(doc.contains("Ada to Me"))
    #expect(doc.contains("Carl to Me"))
    #expect(doc.contains("data-message-id=\"m1\""))
    #expect(doc.contains("data-message-id=\"m2\""))
    #expect(doc.contains("aria-label=\"Reply to Ada\""))
    #expect(doc.contains("data-zen-action=\"reply\""))
    #expect(doc.contains("data-zen-action=\"reply-all\""))
    #expect(doc.contains("data-zen-action=\"forward\""))
    #expect(doc.contains("data-zen-action=\"resume-draft\""))
    #expect(doc.components(separatedBy: "data-zen-inline-reply-slot").count - 1 == 2)
    #expect(!doc.contains("aria-label=\"Star\""))
    #expect(!doc.contains("aria-label=\"React\""))
    #expect(doc.contains("aria-label=\"More message actions\""))
}

@Test func inlineReplySlotsFollowTheirExactMessagesAndRemainAppOwned() throws {
    let doc = EmailHTMLDocument.makeRendered(
        messages: [
            message("m1", sender: "Ada"),
            message("m2", sender: "Carl"),
            message("m3", sender: "Lin"),
        ]
    ).parentHTML

    let firstMessage = try #require(doc.range(of: #"class="zen-msg" data-message-id="m1""#))
    let firstSlot = try #require(doc.range(
        of: #"class="zen-inline-reply-slot" data-zen-inline-reply-slot data-message-id="m1""#
    ))
    let secondMessage = try #require(doc.range(of: #"class="zen-msg" data-message-id="m2""#))

    #expect(firstMessage.lowerBound < firstSlot.lowerBound)
    #expect(firstSlot.lowerBound < secondMessage.lowerBound)
    #expect(doc.contains(".zen-inline-reply-slot.is-active"))
    #expect(doc.contains(".zen-inline-reply-slot.has-draft"))
}

@Test func inlineReplyScrollPlacesTheEditorBottomAtTheViewportBottom() {
    #expect(
        InlineReplyViewportPlacement.scrollOffset(
            bodyOriginY: 120,
            anchorY: 860,
            replyHeight: 260,
            viewportHeight: 720
        ) == 520
    )
    #expect(
        InlineReplyViewportPlacement.scrollOffset(
            bodyOriginY: 20,
            anchorY: 40,
            replyHeight: 220,
            viewportHeight: 720
        ) == 0,
        "A reply already fully visible must not push the conversation past its top"
    )
}

@Test func attachmentsRenderInsideOnlyTheirOwningMessage() throws {
    let first = MessageAttachment(
        id: "brief",
        messageID: "m1",
        filename: "launch-brief.pdf",
        mimeType: "application/pdf",
        sizeBytes: 4_096
    )
    let second = MessageAttachment(
        id: "sheet",
        messageID: "m2",
        filename: "forecast.xlsx",
        mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        sizeBytes: 8_192
    )
    let inline = MessageAttachment(
        id: "hero",
        messageID: "m2",
        filename: "hero.png",
        mimeType: "image/png",
        sizeBytes: 1_024,
        contentID: "hero",
        inline: true
    )
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("m1"), message("m2")],
        attachmentsByMessageID: [
            "m1": [first],
            "m2": [second, inline],
        ]
    )
    let document = rendered.parentHTML
    let firstStart = try #require(document.range(of: #"data-message-id="m1""#))
    let secondStart = try #require(document.range(of: #"data-message-id="m2""#))
    let firstCard = document[firstStart.lowerBound..<secondStart.lowerBound]
    let secondCard = document[secondStart.lowerBound...]

    #expect(firstCard.contains("launch-brief.pdf"))
    #expect(!firstCard.contains("forecast.xlsx"))
    #expect(secondCard.contains("forecast.xlsx"))
    #expect(!secondCard.contains("hero.png"), "Inline body images must not duplicate as files")
    #expect(rendered.attachmentIDsByMessageID["m1"] == ["brief"])
    #expect(rendered.attachmentIDsByMessageID["m2"] == ["sheet"])
    #expect(document.contains(#"data-zen-action="open-attachment""#))
    #expect(document.contains(#"data-zen-action="save-attachment""#))
}

@Test func pendingOutgoingCardPlacesOnlyItsExactUndoStatusBesideTheMessage() throws {
    let presentation = PendingSendPresentation(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        actionID: "send-1",
        accountID: "account-1",
        createdAt: Date(timeIntervalSince1970: 1_780_000_000),
        executeAfter: Date(timeIntervalSince1970: 1_780_000_010),
        email: OutgoingEmail(
            to: ["ada@example.com"],
            subject: "Re: Pending",
            bodyHTML: "<p>Still in the undo window</p>",
            fromIdentity: SendAsIdentity(
                email: "me@example.com",
                displayName: "Me",
                signatureHTML: "",
                isPrimary: true
            ),
            threadID: "t1",
            draftID: "reply:t1"
        ),
        phase: .undoable
    )
    let pending = try #require(PendingSendMessageProjection.make(presentation))
    let doc = EmailHTMLDocument.makeRendered(
        messages: [pending],
        pendingSendStates: [PendingSendRenderState(presentation)]
    ).parentHTML

    #expect(doc.contains(#"data-message-id="pending-send:00000000-0000-0000-0000-000000000001""#))
    #expect(doc.contains(#"data-zen-pending-send"#))
    #expect(doc.contains(#"data-zen-action="undo-send""#))
    #expect(doc.contains("Sending in 10s"))
    #expect(!doc.contains(#"data-zen-action="reply""#))
    #expect(!doc.contains(#"data-zen-action="reply-all""#))
    #expect(!doc.contains(#"data-zen-action="forward""#))
    #expect(!doc.contains("aria-label=\"More message actions\""))
    #expect(doc.contains(#"<article class="zen-msg zen-msg-latest zen-msg-pending zen-msg-arrival""#))
    #expect(!doc.contains(#"<details class="zen-msg zen-msg-latest"#))
    #expect(doc.contains("zen-msg-pending zen-msg-arrival"))
    #expect(doc.contains("@media (prefers-reduced-motion: reduce)"))
}

@Test func expandedMessageDisclosesItsExactEnvelopeIncludingCcAndBcc() {
    let rendered = EmailHTMLDocument.makeRendered(messages: [
        message(
            "m1",
            sender: "Morgan",
            subject: "Contract <review>",
            recipients: [
                MessageRecipient(name: "Alex Rivera", email: "alex@example.test", kind: "to"),
                MessageRecipient(name: "Casey Morgan", email: "casey@example.test", kind: "cc"),
                MessageRecipient(name: nil, email: "archive@example.test", kind: "bcc"),
            ]
        )
    ])
    let doc = rendered.parentHTML

    #expect(rendered.messageIDs == ["m1"])
    #expect(doc.contains("Morgan to Alex &amp; Casey"))
    #expect(doc.contains(#"<dt>from</dt>"#))
    #expect(doc.contains(#"<dt>to</dt>"#))
    #expect(doc.contains(#"<dt>cc</dt>"#))
    #expect(doc.contains(#"<dt>bcc</dt>"#))
    #expect(doc.contains("Casey Morgan"))
    #expect(doc.contains("archive@example.test"))
    #expect(doc.contains("Contract &lt;review&gt;"))
    #expect(doc.contains(#"class="zen-envelope-details""#))
    #expect(doc.contains(#"aria-expanded="false""#))
}

@Test func messageHeaderReadsLikeAConversationAndKeepsExactAddressesInDisclosure() throws {
    let inbound = MailMessage(
        id: "m1",
        threadID: "t1",
        senderName: "Clara Silva",
        senderEmail: "clara@silva.photo",
        subject: "Photos",
        timestamp: 1_780_000_000,
        bodyHTML: "<p>Latest selects attached.</p>",
        bodyText: "Latest selects attached.",
        recipients: [
            MessageRecipient(name: "Demo User", email: "demo@swiftmail.example", kind: "to"),
            MessageRecipient(name: "Daniel Brooks", email: "daniel@brooks.dev", kind: "cc"),
            MessageRecipient(name: "Jonah Williams", email: "jonah@fieldwork.design", kind: "cc"),
        ]
    )
    let doc = EmailHTMLDocument.makeRendered(
        messages: [inbound],
        currentUserEmail: "demo@swiftmail.example"
    ).parentHTML
    let senderLineStart = try #require(doc.range(of: #"<span class="zen-sender-line">"#))
    let senderLineEnd = try #require(
        doc.range(of: #"</span><span class="zen-secondary-line">"#)
    )
    let senderLine = doc[senderLineStart.lowerBound..<senderLineEnd.lowerBound]

    #expect(doc.contains("Clara to Me, Daniel &amp; Jonah"))
    #expect(senderLine.contains("Clara to Me, Daniel &amp; Jonah"))
    #expect(!senderLine.contains("clara@silva.photo"))
    #expect(doc.contains("clara@silva.photo"))
    #expect(doc.contains("demo@swiftmail.example"))
    #expect(doc.contains(#"class="zen-conversation-toggle zen-recipient-toggle""#))
    #expect(doc.contains(#"class="zen-envelope-details""#))
}

@Test func outgoingMessageHeaderCallsTheActiveAccountMe() {
    let outbound = MailMessage(
        id: "m1",
        threadID: "t1",
        senderName: "Demo User",
        senderEmail: "demo@swiftmail.example",
        subject: "Re: Photos",
        timestamp: 1_780_000_000,
        bodyHTML: "<p>Looks good.</p>",
        bodyText: "Looks good.",
        recipients: [
            MessageRecipient(name: "Clara Silva", email: "clara@silva.photo", kind: "to"),
            MessageRecipient(name: "Daniel Brooks", email: "daniel@brooks.dev", kind: "cc"),
        ]
    )
    let doc = EmailHTMLDocument.makeRendered(
        messages: [outbound],
        currentUserEmail: "DEMO@SWIFTMAIL.EXAMPLE"
    ).parentHTML

    #expect(doc.contains("Me to Clara &amp; Daniel"))
}

@Test func threadRowsKeepOneCompactGeometryAndAuthoredPreviewOnly() {
    let older = MailMessage(
        id: "m1",
        threadID: "t1",
        senderName: "Alex Rivera",
        senderEmail: "alex@example.test",
        subject: "",
        timestamp: 1_780_000_000,
        bodyHTML: "<p>Current update</p><div class=\"gmail_quote\">Older mail</div>",
        bodyText: "Current update is attached. Regards, Alex On Sun, Jun 21, 2026 Sam wrote: Older mail",
        recipients: [MessageRecipient(name: "Me", email: "me@example.test", kind: "to")]
    )
    let doc = EmailHTMLDocument.makeRendered(messages: [older, message("m2")]).parentHTML

    #expect(doc.contains(#"<bdi class="zen-conversation-label" dir="auto">Alex to Me</bdi>"#))
    #expect(doc.contains(#"<bdi class="zen-snippet" dir="auto">Current update is attached.</bdi>"#))
    #expect(!doc.contains("Sam wrote: Older mail"))
    #expect(doc.contains("""
    .zen-msg-header {
      display: flex; align-items: center; gap: 8px;
      position: relative;
      min-height: 48px; box-sizing: border-box;
      padding: 6px 12px; cursor: pointer; user-select: none;
    }
    """))
    #expect(doc.contains("flex: none; width: 28px; height: 28px; border-radius: 50%;"))
    #expect(doc.contains("font-size: 12px; font-weight: 700;"))
    #expect(doc.contains(".zen-msg-meta { min-width: 0; display: flex; flex-direction: column; gap: 0; flex: 1; }"))
    #expect(!doc.contains("details.zen-msg:not([open]) > .zen-msg-header {"))
    #expect(!doc.contains("details.zen-msg:not([open]) .zen-avatar {"))
    #expect(!doc.contains("details.zen-msg:not([open]) .zen-msg-meta {"))
    #expect(doc.contains("details.zen-msg:not([open]) .zen-recipient-toggle,"))
    #expect(doc.contains("details.zen-msg[open] .zen-conversation-label,"))
    #expect(doc.contains(".zen-msg:not(.zen-msg-latest)::after {"))
    #expect(doc.contains(#"content: ""; position: absolute; left: 12px; right: 12px; bottom: 0;"#))
}

@Test func documentPathChangesWhenVisibleMetadataOrAvatarChanges() {
    let original = message("m1", sender: "Ada", body: "<p>one</p>")
    let metadataChanged = message("m1", sender: "Bea", body: "<p>one</p>")
    let first = EmailHTMLDocument.makeRendered(messages: [original])
    let second = EmailHTMLDocument.makeRendered(messages: [metadataChanged])
    let avatar = EmailHTMLDocument.makeRendered(
        messages: [original],
        messageAvatars: ["ada@example.com": "data:image/png;base64,AAAA"]
    )

    #expect(first.entryPath != second.entryPath)
    #expect(first.entryPath != avatar.entryPath)
}

@Test func threadRenderedDocumentServesBodiesFromAppOwnedScheme() {
    let body = "<img src=\"https://cdn.example.test/logo.png\"><table><tr><td>hello</td></tr></table>"
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("m1", body: body), message("m2", body: "<p>second</p>")],
        remoteImages: false
    )
    let framePath = "/message/\(rendered.entryPath)/0"

    #expect(rendered.parentHTML.contains("src=\"zenmail-render://email\(framePath)\""))
    #expect(rendered.parentHTML.contains("frame-src zenmail-render:"))
    #expect(!rendered.parentHTML.contains(body))
    #expect(!rendered.parentHTML.contains("&lt;img src=&quot;https://cdn.example.test/logo.png&quot;&gt;"))
    let frame = frameHTML(framePath, in: rendered)
    #expect(rendered.deferredFrameDocuments.keys.contains(framePath))
    #expect(frame.contains(body))
    #expect(frame.contains("frame-src 'none'"))
    #expect(frame.contains("img-src data: cid: zenmail-render:;"))
    #expect(frame.contains("--zen-link-color: var(--NSColor_linkColor, LinkText)"))
    #expect(frame.contains("a { color: var(--zen-link-color); }"))
    #expect(!frame.contains("var(--zen-email-link)"))
}

@Test func threadRenderedDocumentRewritesCIDImagesToLazySchemeResources() throws {
    let attachment = MessageAttachment(
        id: "image-1", messageID: "m1", filename: "logo.png",
        mimeType: "image/png", sizeBytes: 4, contentID: "logo@example.test", inline: true
    )
    let resource = try #require(EmailInlineImageResource(accountID: "account-1", attachment: attachment))
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("m1", body: #"<p><img src="cid:Logo%40Example.Test"></p>"#)],
        inlineImageResources: ["m1": ["logo@example.test": resource]]
    )
    let framePath = "/message/\(rendered.entryPath)/0"
    let frame = rendered.frameDocuments[framePath] ?? ""
    let resourcePath = try #require(rendered.inlineImageResources.keys.first)

    #expect(frame.contains(#"src="zenmail-render://email\#(resourcePath)""#))
    #expect(!frame.contains("cid:Logo"))
    #expect(!frame.contains("base64"))
    #expect(rendered.inlineImageResources[resourcePath] == resource)
}

@Test func schemeBackedStyledFrameUsesForcedLightContract() {
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("m1", body: "<div style=\"background:#fff\"><a href=\"https://example.test\">receipt</a></div>")]
    )
    let framePath = "/message/\(rendered.entryPath)/0"
    let frame = rendered.frameDocuments[framePath] ?? ""

    #expect(rendered.parentHTML.contains("src=\"zenmail-render://email\(framePath)\""))
    #expect(frame.contains("class=\"zen-mail-forced-light\""))
    #expect(frame.contains("color-scheme: light"))
    #expect(frame.contains("--zen-link-color: #0b66c3"))
    #expect(frame.contains("a { color: var(--zen-link-color); }"))
    #expect(!frame.contains("var(--zen-email-link)"))
}

@Test func schemeBackedStyledFrameStartsLightSafeBeforeDarkPolicyCommits() {
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("m1", body: "<div style=\"background-color:#ffffff;color:#111111\">receipt</div>")],
        darkMode: true
    )
    let framePath = "/message/\(rendered.entryPath)/0"
    let frame = rendered.frameDocuments[framePath] ?? ""

    #expect(frame.contains(#"class="zen-mail-forced-light""#))
    #expect(frame.contains(#"data-zenmail-requested-dark-mode="true""#))
    #expect(frame.contains(#"data-zenmail-appearance="pending""#))
    #expect(frame.contains(#"<html class="zen-mail-forced-light" data-zenmail-requested-dark-mode="true" data-zenmail-appearance="pending" data-zenmail-remote-images="true">"#))
    #expect(frame.contains(##" style="background-color:#ffffff;color:#111111""##))
    #expect(!frame.contains("data-zenmail-light-style"))
    #expect(frame.contains(#":root[data-zenmail-appearance="pending"] .zen-email-canvas"#))
    #expect(!frame.lowercased().contains("<script"))
}

@Test func singleBodyDocumentStartsLightSafeBeforeDarkPolicyCommits() {
    let doc = EmailHTMLDocument.make(
        bodyHTML: #"<div style="background-color:#ffffff;color:#111111">receipt</div>"#,
        darkMode: true
    )

    #expect(doc.contains(#"class="zen-mail-forced-light""#))
    #expect(doc.contains(#"data-zenmail-requested-dark-mode="true""#))
    #expect(doc.contains(#"data-zenmail-appearance="pending""#))
    #expect(doc.contains(#"<html class="zen-mail-forced-light" data-zenmail-requested-dark-mode="true" data-zenmail-appearance="pending">"#))
    #expect(doc.contains(##" style="background-color:#ffffff;color:#111111""##))
    #expect(doc.contains(":root.zen-mail-forced-light"))
    #expect(doc.contains(#":root[data-zenmail-appearance="pending"] .zen-email-canvas"#))
}

@Test func singleBodyFallbackAlsoCollapsesQuotedHistoryByDefault() {
    let doc = EmailHTMLDocument.make(
        bodyHTML: #"<p>Current reply</p><div class="gmail_quote"><p>Older reply</p></div>"#
    )

    // Cold/fallback and Zen rendering must match the normal thread frame so
    // history never flashes open or depends on which cache path won the race.
    #expect(doc.contains(#"<details class="zen-quoted-history">"#))
    #expect(!doc.contains(#"<details class="zen-quoted-history" open>"#))
}

@Test func replyQuoteDocumentPreservesSanitizedRichMarkupAndBlocksRemoteImages() {
    let sanitized = MailHTMLSanitizer.sanitize("""
    <div class="gmail_quote">
      <blockquote>
        <p><strong>Rich</strong> <a href="https://example.test">link</a></p>
        <table><tr><td>Cell</td></tr></table>
        <img src="https://images.example.test/tracker.png">
      </blockquote>
    </div>
    """)
    let rendered = EmailHTMLDocument.makeRenderedQuote(
        bodyHTML: sanitized,
        inlineImageResources: [:],
        darkMode: true
    )
    let doc = rendered.parentHTML

    #expect(doc.contains("<strong>Rich</strong>"))
    #expect(doc.contains(#"href="https://example.test""#))
    #expect(doc.contains("<table>"))
    #expect(doc.contains(#"class="gmail_quote""#))
    #expect(doc.contains("<blockquote"))
    #expect(!doc.contains(#"<details class="zen-quoted-history""#))
    #expect(doc.contains("img-src data: cid: zenmail-render:;"))
    #expect(!doc.contains("img-src data: cid: zenmail-render: http: https:"))
    #expect(doc.contains(#"data-zenmail-remote-images="false""#))
    #expect(doc.contains(#"data-zenmail-dark-mode="true""#))
}

@Test func replyQuoteDocumentRewritesCIDImagesToRegisteredSchemeResources() throws {
    let attachment = MessageAttachment(
        id: "quote-image", messageID: "m1", filename: "logo.png",
        mimeType: "image/png", sizeBytes: 4, contentID: "logo@example.test", inline: true
    )
    let resource = try #require(EmailInlineImageResource(accountID: "account-1", attachment: attachment))
    let rendered = EmailHTMLDocument.makeRenderedQuote(
        bodyHTML: #"<div class="gmail_quote"><blockquote><img src="cid:Logo%40Example.Test"></blockquote></div>"#,
        inlineImageResources: ["logo@example.test": resource],
        darkMode: false
    )
    let resourcePath = try #require(rendered.inlineImageResources.keys.first)

    #expect(rendered.parentHTML.contains(#"src="zenmail-render://email\#(resourcePath)""#))
    #expect(!rendered.parentHTML.contains("cid:Logo"))
    #expect(resourcePath.hasPrefix("/resource/\(rendered.entryPath)/quote/"))
    #expect(rendered.inlineImageResources[resourcePath] == resource)
}

@Test func schemeBackedStyledFrameKeepsForcedLightInLightMode() {
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("m1", body: "<div style=\"background:#fff;color:#111\">receipt</div>")],
        darkMode: false
    )
    let framePath = "/message/\(rendered.entryPath)/0"
    let frame = rendered.frameDocuments[framePath] ?? ""

    #expect(frame.contains(#"<html class="zen-mail-forced-light""#))
    #expect(!frame.contains(#"<html data-zenmail-dark-mode="true""#))
}

@Test func latestMessageIsPinnedOpenWhileEarlierOnesRemainCollapsible() {
    let doc = EmailHTMLDocument.makeRendered(messages: [message("m1"), message("m2")]).parentHTML

    // Older cards remain native disclosures, while the newest card is not a
    // disclosure at all and therefore cannot be collapsed by its header.
    #expect(doc.contains(#"<details class="zen-msg" data-message-id="m1" data-sender-email="ada@example.com">"#))
    #expect(doc.contains(#"<article class="zen-msg zen-msg-latest" data-message-id="m2" data-sender-email="ada@example.com" aria-label="Latest message">"#))
    #expect(doc.contains(#"<header class="zen-msg-header">"#))
    #expect(doc.contains(#"aria-label="Latest message""#))
    #expect(doc.contains(#"class="zen-msg-trailing""#))
    #expect(doc.contains(".zen-msg-latest .zen-conversation-label { display: none; }"))
    #expect(doc.contains(".zen-msg:not(.zen-msg-latest)::after {"))
    #expect(doc.components(separatedBy: #"<article class="zen-msg zen-msg-latest""#).count - 1 == 1)
    #expect(!doc.contains(#"<details class="zen-msg zen-msg-latest""#))
    #expect(doc.contains(".zen-msg-latest > .zen-msg-header { cursor: default; }"))
    #expect(!doc.contains("toggleMsg"))
    #expect(!doc.contains("onclick="))
}

@Test func messageFramesHaveAnAccessibleNameWithoutAHoverTooltip() {
    let doc = EmailHTMLDocument.makeRendered(messages: [message("m1")]).parentHTML

    #expect(doc.contains(#"aria-label="Message body""#))
    #expect(!doc.contains(#"title="Message body""#))
}

@Test func longThreadsHideTheMiddleBehindACountBubble() {
    // First, penultimate, and latest stay visible; the middle
    // collapses behind a count button. 6 messages → 3 hidden.
    let doc = EmailHTMLDocument.makeRendered(messages: (1...6).map { message("m\($0)") }).parentHTML

    #expect(doc.contains("<details class=\"history-group\">"))
    #expect(doc.contains(#"<span class="history-count-btn">3</span>"#))
    #expect(doc.components(separatedBy: #"<span class="history-divider""#).count - 1 == 2)
    #expect(!doc.contains("toggleHistoryGroup"))
}

@Test func expandedLongThreadHistoryKeepsMessageCardsFlushWithTheirSiblings() {
    let doc = EmailHTMLDocument.makeRendered(messages: (1...25).map { message("m\($0)") }).parentHTML

    // The disclosure button may be inset, but the disclosure container must
    // remain full-width. Otherwise every message revealed beneath it inherits
    // the container padding and appears incorrectly nested.
    // Equal flexible dividers keep the count centered between two independent
    // lines instead of pinning it to one divider's leading edge.
    #expect(doc.contains(".history-group { min-height: 38px; box-sizing: border-box; }"))
    #expect(doc.contains("display: flex; align-items: center; min-height: 38px; padding: 0 12px;"))
    #expect(doc.contains("flex: 1 1 0; height: 1px; background: var(--zen-separator-color);"))
    #expect(doc.contains("flex: 0 0 auto; margin: 0 8px;"))
    #expect(!doc.contains(".history-group::before {"))
}

@Test func openedLongThreadHistoryRemovesTheCountSeparator() {
    let doc = EmailHTMLDocument.makeRendered(messages: (1...25).map { message("m\($0)") }).parentHTML

    // Once the hidden messages are disclosed, the temporary count separator
    // must leave no bubble or spacer between ordinary message cards.
    #expect(doc.contains(".history-group[open] { min-height: 0; }"))
    #expect(doc.contains(".history-group[open] > summary { display: none; }"))
    #expect(doc.contains(".zen-msg:has(+ .history-group:not([open]))::after { display: none; }"))
}

@Test func readingPaneRemountCollapsesPreviouslyOpenedThreadHistory() throws {
    let source = try String(
        contentsOf: threadDocumentSourceURL("Views/EmailBodyWebView.swift"),
        encoding: .utf8
    )

    #expect(source.contains(
        "WebKitWarmer.shared.collapseThreadHistory(in: document, surface: surface)"
    ))
}

private func threadDocumentSourceURL(_ relativePath: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../Sources/ZenMailNative/\(relativePath)")
        .standardizedFileURL
}

@Test func longThreadsLoadOnlyTheExpandedMessageFrameEagerly() {
    let doc = EmailHTMLDocument.makeRendered(messages: (1...25).map { message("m\($0)") }).parentHTML

    #expect(doc.components(separatedBy: #"loading="eager""#).count - 1 == 1)
    #expect(doc.components(separatedBy: #"loading="lazy""#).count - 1 == 24)
    #expect(doc.components(separatedBy: #" src="zenmail-render:"#).count - 1 == 1)
    #expect(doc.components(separatedBy: #" data-src="zenmail-render:"#).count - 1 == 24)
}

@Test func threadCardsPreserveQuotedHistoryBehindItsDisclosure() {
    let rendered = EmailHTMLDocument.makeRendered(messages: [
        message("m1", body: #"<p>First message</p>"#),
        message(
            "m2",
            body: #"<p>Current reply</p><div class="gmail_quote"><p>Duplicated first message</p></div>"#
        ),
    ])
    let newestFrame = rendered.frameDocuments["/message/\(rendered.entryPath)/1"] ?? ""

    #expect(newestFrame.contains("Current reply"))
    #expect(newestFrame.contains("Duplicated first message"))
    #expect(newestFrame.contains("zen-quoted-history"))
}

@Test func deeplyQuotedLongThreadKeepsOnlyOneFrameActiveAtLaunch() throws {
    let quote = String(repeating: "Previously quoted history ", count: 400)
    let messages = (1...28).map { index in
        message(
            "m\(index)",
            body: "<p>Current reply \(index)</p><div class=\"gmail_quote\"><p>\(quote)</p></div>"
        )
    }
    let rendered = EmailHTMLDocument.makeRendered(messages: messages, darkMode: true)

    #expect(rendered.parentHTML.components(separatedBy: #" src="zenmail-render:"#).count - 1 == 1)
    #expect(rendered.parentHTML.components(separatedBy: #" data-src="zenmail-render:"#).count - 1 == 27)
    #expect(rendered.parentHTML.contains("data-zenmail-appearance-ready"))
    #expect(rendered.frameDocuments.count == 1)
    #expect(rendered.deferredFrameDocuments.count == 27)
    let eager = try #require(rendered.frameDocuments.values.first)
    let deferredPath = try #require(rendered.deferredFrameDocuments.keys.first)
    let deferred = frameHTML(deferredPath, in: rendered)
    for frame in [eager, deferred] {
        #expect(frame.contains("Previously quoted history"))
        #expect(frame.contains("zen-quoted-history"))
        #expect(frame.contains(#"data-zenmail-requested-dark-mode="true""#))
        #expect(frame.contains(#"data-zenmail-dark-mode="true""#))
        #expect(!frame.contains(#"class="zen-mail-forced-light""#))
    }
}

@Test func oversizedStyledThreadMessageStartsLightSafeAndPreservesHTML() {
    let largeStyledBody = #"<div style="color:#111">"#
        + String(repeating: "Complete original content ", count: 2_000)
        + "</div>"
    let rendered = EmailHTMLDocument.makeRendered(
        messages: [message("large", body: largeStyledBody)],
        darkMode: true
    )
    let frame = rendered.frameDocuments["/message/\(rendered.entryPath)/0"] ?? ""

    #expect(frame.contains("Complete original content"))
    #expect(frame.contains(#"class="zen-mail-forced-light""#))
    #expect(frame.contains(#"data-zenmail-requested-dark-mode="true""#))
    #expect(frame.contains(#"data-zenmail-appearance="pending""#))
    #expect(frame.contains(#"<html class="zen-mail-forced-light" data-zenmail-requested-dark-mode="true" data-zenmail-appearance="pending" data-zenmail-remote-images="true">"#))
    #expect(frame.contains(#"<div style="color:#111""#))
    #expect(!frame.contains("data-zenmail-light-style"))
}

@MainActor @Test func appClientScriptActivatesADeferredFrameWhenItsMessageOpens() {
    #expect(WebKitWarmer.heightInvalidationScript.contains("iframe[data-src]"))
    #expect(WebKitWarmer.heightInvalidationScript.contains("frame.src = frame.dataset.src"))
    #expect(WebKitWarmer.heightInvalidationScript.contains("event.target"))
    #expect(WebKitWarmer.heightInvalidationScript.contains("details.zen-msg[open]"))
}

@MainActor @Test func messageActionsUseAnIsolatedMainFrameBridgeAndCommittedMessageAllowlist() throws {
    let source = try String(
        contentsOf: threadDocumentSourceURL("Support/WebKitWarmer.swift"),
        encoding: .utf8
    )

    #expect(WebKitWarmer.messageActionScript.contains("data-zen-action"))
    #expect(WebKitWarmer.messageActionScript.contains("message.dataset.messageId"))
    #expect(WebKitWarmer.messageActionScript.contains("postMessage"))
    #expect(WebKitWarmer.messageActionScript.contains("knownPendingMessageIDs"))
    #expect(WebKitWarmer.messageActionScript.contains("requestAnimationFrame(updatePendingChrome)"))
    #expect(WebKitWarmer.messageActionScript.contains("message.classList.remove('zen-msg-arrival')"))
    #expect(WebKitWarmer.messageActionScript.contains("closest('.zen-msg')"))
    #expect(WebKitWarmer.messageActionScript.contains("action.dataset.zenAttachmentId"))
    #expect(WebKitWarmer.messageActionScript.contains("querySelectorAll('.zen-msg-pending')"))
    #expect(!WebKitWarmer.messageActionScript.contains("closest('details.zen-msg')"))
    #expect(source.contains("forMainFrameOnly: true"))
    #expect(source.contains("in: messageActionContentWorld"))
    #expect(source.contains("message.frameInfo.isMainFrame"))
    #expect(source.contains("document.messageIDs.contains(messageID)"))
    #expect(source.contains("document.attachmentIDsByMessageID[messageID]?.contains(attachmentID)"))
    #expect(WebKitWarmer.inlineReplyLayoutScript.contains("marker.title || 'Draft'"))
    #expect(WebKitWarmer.inlineReplyLayoutScript.contains("title.textContent"))
    #expect(WebKitWarmer.inlineReplyLayoutScript.contains("message.open = true"))
    #expect(WebKitWarmer.inlineReplyLayoutScript.contains("history.open = true"))
    #expect(!WebKitWarmer.inlineReplyLayoutScript.contains("innerHTML"))
}

@Test func multiplePendingRepliesRenderInOrderAndPhaseChangesInvalidateTheDocument() throws {
    let start = Date(timeIntervalSince1970: 1_780_000_000)
    let makePending: (UUID, String, String) -> PendingSendPresentation = { id, actionID, body in
        PendingSendPresentation(
            id: id,
            actionID: actionID,
            accountID: "account-1",
            createdAt: start,
            executeAfter: start.addingTimeInterval(10),
            email: OutgoingEmail(
                to: ["ada@example.com"],
                subject: "Re: Two sends",
                bodyHTML: "<p>\(body)</p>",
                threadID: "t1",
                draftID: "reply:\(actionID)"
            ),
            phase: .undoable
        )
    }
    let first = makePending(
        UUID(uuidString: "00000000-0000-0000-0000-000000000011")!,
        "send-11",
        "First follow-up"
    )
    var second = makePending(
        UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
        "send-12",
        "Second follow-up"
    )
    let metadata = ReadingPaneRenderMetadata.make(
        threadID: "t1",
        revision: 4,
        accountID: "account-1",
        messages: [message("received")],
        fallbackHTML: "",
        attachmentsByMessageID: [:],
        pendingSends: [first, second]
    )
    let firstID = PendingSendMessageProjection.messageID(for: first)
    let secondID = PendingSendMessageProjection.messageID(for: second)

    #expect(metadata.messages.map(\.id) == ["received", firstID, secondID])
    #expect(metadata.pendingSendStates.map(\.messageID) == [firstID, secondID])
    #expect(
        metadata.documentAssetKey(remoteImages: true, darkMode: false) != nil,
        "Pending chrome should stay on the id-only fast cache path so its entrance is immediate"
    )

    let firstIdentifier = EmailHTMLDocument.renderCacheIdentifier(
        messages: metadata.messages,
        pendingSendStates: metadata.pendingSendStates
    )
    second.phase = .dispatching
    let changedStates = [PendingSendRenderState(first), PendingSendRenderState(second)]
    let secondIdentifier = EmailHTMLDocument.renderCacheIdentifier(
        messages: metadata.messages,
        pendingSendStates: changedStates
    )

    #expect(firstIdentifier != secondIdentifier)
    let firstAssetKey = try #require(
        metadata.documentAssetKey(remoteImages: true, darkMode: false)
    )
    let changedAssetKey = EmailDocumentAssetKey(
        accountID: "account-1",
        threadID: "t1",
        messages: metadata.messages,
        inlineImageResources: metadata.inlineImageResources,
        remoteImages: true,
        darkMode: false,
        pendingSendStates: changedStates
    )
    #expect(firstAssetKey != changedAssetKey)
    let html = EmailHTMLDocument.makeRendered(
        messages: metadata.messages,
        pendingSendStates: metadata.pendingSendStates
    ).parentHTML
    let firstRange = try #require(html.range(of: #"data-message-id="\#(firstID)""#))
    let secondRange = try #require(html.range(of: #"data-message-id="\#(secondID)""#))
    #expect(firstRange.lowerBound < secondRange.lowerBound)
    #expect(html.components(separatedBy: "data-zen-pending-send").count - 1 == 2)
    #expect(html.contains(#"<details class="zen-msg zen-msg-pending zen-msg-arrival" data-message-id="\#(firstID)""#))
    #expect(html.contains(#"<article class="zen-msg zen-msg-latest zen-msg-pending zen-msg-arrival" data-message-id="\#(secondID)""#))
}

@Test func shortThreadsHaveNoHistoryBubble() {
    let doc = EmailHTMLDocument.makeRendered(messages: (1...3).map { message("m\($0)") }).parentHTML
    // The stylesheet always ships the class; the disclosure itself must not render.
    #expect(!doc.contains("<details class=\"history-group\">"))
}

@Test func senderNamesAreEscapedInCardHeaders() {
    let doc = EmailHTMLDocument.makeRendered(messages: [message("m1", sender: "A <img onerror=x>")]).parentHTML
    #expect(!doc.contains("<img onerror"))
    #expect(doc.contains("&lt;img onerror"))
}

@Test func cardHeadersUseCachedSenderAvatarsWhenProvided() {
    let dataURI = "data:image/png;base64,AAAA"
    let doc = EmailHTMLDocument.makeRendered(
        messages: [message("m1", sender: "Acme")],
        messageAvatars: ["acme@example.com": dataURI]
    ).parentHTML

    #expect(doc.contains("class=\"zen-avatar has-img\""))
    #expect(doc.contains("class=\"zen-avatar-img\""))
    #expect(doc.contains("src=\"\(dataURI)\""))
    #expect(doc.contains("object-fit: contain"))
    #expect(doc.contains("background: Canvas"))
    #expect(!doc.contains("class=\"zen-avatar has-img\" aria-hidden=\"true\" style=\"background:"))
    #expect(!doc.contains(".zen-avatar.has-img { overflow: hidden; border:"))
    #expect(doc.contains("""
    .zen-avatar.has-img {
      overflow: hidden;
      box-sizing: border-box;
      background: Canvas;
    }
    """))
    #expect(!doc.contains(">A</span><span class=\"zen-msg-meta\""))
}

@Test func emptyMessageListFallsBackToTheSingleBodyDocument() {
    let doc = EmailHTMLDocument.makeRendered(messages: [], fallbackHTML: "<p>preview body</p>").parentHTML
    #expect(doc.contains("<p>preview body</p>"))
    #expect(!doc.contains("zen-msg-header"))
}

// MARK: - Document security

@Test func threadDocumentShipsNoExecutableDocumentScript() {
    let doc = EmailHTMLDocument.makeRendered(messages: [message("m1")]).parentHTML

    #expect(doc.contains("Content-Security-Policy"))
    #expect(doc.contains("frame-src zenmail-render:"))
    #expect(!doc.lowercased().contains("<script"))
    #expect(!doc.contains("onclick="))
}

@Test func threadDocumentChromeUsesSystemColorFallbackVariables() {
    let doc = EmailHTMLDocument.makeRendered(messages: [message("m1")]).parentHTML

    #expect(doc.contains(#"<style data-zenmail-owned-style="true">"#))
    #expect(doc.contains("--zen-label-color: var(--NSColor_labelColor, CanvasText)"))
    #expect(doc.contains("--zen-text-color: var(--NSColor_textColor, CanvasText)"))
    #expect(doc.contains("--zen-secondary-label-color: var(--NSColor_secondaryLabelColor, GrayText)"))
    #expect(doc.contains("--zen-link-color: var(--NSColor_linkColor, LinkText)"))
    #expect(doc.contains("--zen-separator-color: var(--NSColor_separatorColor, rgba(127,127,127,0.28))"))
    #expect(doc.contains(".zen-conversation-label, .zen-conversation-toggle {"))
    #expect(doc.contains("max-width: 100%; overflow: hidden; text-overflow: ellipsis;"))
    #expect(doc.contains("font-size: 14px; font-weight: 700; color: var(--zen-label-color);"))
    #expect(doc.contains(".zen-date, .zen-snippet { font-size: 12px; color: var(--zen-secondary-label-color);"))
    #expect(!doc.contains("color: CanvasText;"))
}

@Test func lightThreadChromeOverridesWebKitSecondaryTextWithReadableContrast() {
    let doc = EmailHTMLDocument.makeRendered(messages: [message("m1")], darkMode: false).parentHTML

    // WebKit's AppKit color variable can resolve too faintly on a white email
    // canvas. App-owned sender metadata must remain readable without changing
    // colors authored inside the email body.
    #expect(doc.contains(#":root:not([data-zenmail-dark-mode="true"]) {"#))
    #expect(doc.contains("--zen-secondary-label-color: #626267;"))
}

@Test func remoteImagesLoadByDefaultButCanBeCSPBlocked() {
    let body = "<img src=\"https://cdn.example.test/logo.png\">"
    let allowed = EmailHTMLDocument.make(bodyHTML: body)
    let blocked = EmailHTMLDocument.make(bodyHTML: body, remoteImages: false)

    #expect(allowed.contains("https://cdn.example.test/logo.png"))
    #expect(allowed.contains("img-src data: cid: zenmail-render: http: https:"))
    #expect(blocked.contains("https://cdn.example.test/logo.png"))
    #expect(blocked.contains("img-src data: cid: zenmail-render:;"))
}

@Test func remoteImageBlockingPropagatesIntoMessageFrames() {
    let body = "<img src=\"https://cdn.example.test/logo.png\">"
    let rendered = EmailHTMLDocument.makeRendered(messages: [message("m1", body: body)], remoteImages: false)
    let frame = rendered.frameDocuments["/message/\(rendered.entryPath)/0"] ?? ""

    #expect(rendered.parentHTML.contains("img-src data: cid: zenmail-render:;"))
    #expect(frame.contains("img-src data: cid: zenmail-render:;"))
    #expect(frame.contains(body))
    #expect(!rendered.parentHTML.contains(body))
}

@Test func styledMessagesStillGetDarkCSSNotInversionInCardMode() {
    let styled = message("m1", body: "<div style=\"background:#ffffff\">receipt</div>")
    let doc = EmailHTMLDocument.makeRendered(messages: [styled]).parentHTML

    #expect(doc.contains(".zen-email-author-styled"))
    #expect(doc.contains("color-scheme: light"))
    #expect(!doc.contains("img.template { filter:"))
    #expect(!doc.contains("filter: brightness(0) invert(1)"))
    #expect(!doc.contains("applySmartDark"))
    #expect(!doc.contains(".zen-email-canvas { filter:"))
}

@Test func senderTemplateImageClassDoesNotOptIntoDarkFilter() {
    let doc = EmailHTMLDocument.make(bodyHTML: "<img class=\"template\" src=\"cid:icon\">")

    #expect(doc.contains("<img class=\"template\" src=\"cid:icon\">"))
    #expect(!doc.contains("img.template { filter:"))
    #expect(!doc.contains("filter: brightness(0) invert(1)"))
}

@Test func renderedDocumentCacheReusesAnExactWarmDocument() async {
    let cache = EmailDocumentRenderCache(countLimit: 4, totalCostLimit: 1_000_000)
    let input = EmailDocumentRenderInput(
        messages: [],
        fallbackHTML: "<p>Cached</p>",
        messageAvatars: [:],
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let first = await cache.document(for: input)
    let second = await cache.document(for: input)

    #expect(first == second)
    #expect(await cache.debugRenderCount() == 1)

    _ = await cache.document(
        for: EmailDocumentRenderInput(
            messages: [],
            fallbackHTML: "<p>Changed</p>",
            messageAvatars: [:],
            inlineImageResources: [:],
            remoteImages: true,
            darkMode: false
        )
    )
    #expect(await cache.debugRenderCount() == 2)
}

@Test func renderedDocumentAssetHandleSkipsFullBodyFingerprintOnWarmLookup() async {
    let cache = EmailDocumentRenderCache(countLimit: 4, totalCostLimit: 1_000_000)
    let input = EmailDocumentRenderInput(
        messages: [message("m1", body: String(repeating: "cached body ", count: 10_000))],
        fallbackHTML: "",
        messageAvatars: [:],
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let assetKey = EmailDocumentAssetKey(
        accountID: "account-1",
        threadID: "t1",
        messages: input.messages,
        inlineImageResources: input.inlineImageResources,
        remoteImages: input.remoteImages,
        darkMode: input.darkMode
    )

    let first = await cache.document(for: input, assetKey: assetKey)
    let second = await cache.document(for: input, assetKey: assetKey)

    #expect(first == second)
    #expect(await cache.debugRenderCount() == 1)
    #expect(
        await cache.debugFullFingerprintCount() == 0,
        "Immutable Gmail asset handles must reach the warm cache before scanning complete HTML"
    )
}

@Test func renderedDocumentCacheCannotReuseAnUnhydratedLongThreadAsset() async throws {
    let cache = EmailDocumentRenderCache(countLimit: 4, totalCostLimit: 1_000_000)
    let incompleteMessages = (0..<80).map {
        message("m\($0)", body: "", at: 1_780_000_000 + Int64($0))
    }
    let hydratedMessages = (0..<80).map {
        message(
            "m\($0)",
            body: "<p>Hydrated long-thread body \($0)</p>",
            at: 1_780_000_000 + Int64($0)
        )
    }
    let incompleteInput = EmailDocumentRenderInput(
        messages: incompleteMessages,
        fallbackHTML: "",
        messageAvatars: [:],
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let hydratedInput = EmailDocumentRenderInput(
        messages: hydratedMessages,
        fallbackHTML: "",
        messageAvatars: [:],
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let incompleteAssetKey = EmailDocumentAssetKey.reusable(
        accountID: "account-1",
        threadID: "t1",
        messages: incompleteMessages,
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let hydratedAssetKey = try #require(EmailDocumentAssetKey.reusable(
        accountID: "account-1",
        threadID: "t1",
        messages: hydratedMessages,
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    ))

    #expect(incompleteAssetKey == nil)
    _ = await cache.document(for: incompleteInput, assetKey: incompleteAssetKey)
    let hydrated = await cache.document(for: hydratedInput, assetKey: hydratedAssetKey)

    #expect(hydrated.framePaths.count == 80)
    #expect(hydrated.frameDocuments.count == 1)
    #expect(hydrated.deferredFrameDocuments.count == 79)
    #expect(hydrated.frameDocuments.values.contains { $0.contains("Hydrated long-thread body 79") })
    #expect(await cache.debugRenderCount() == 2)
}

@Test func renderedDocumentCacheRebuildsAfterMemoryPressurePurge() async {
    let input = EmailDocumentRenderInput(
        messages: [message("m1", body: "<p>Body</p>")],
        fallbackHTML: "",
        messageAvatars: [:],
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let key = EmailDocumentAssetKey(
        accountID: "account",
        threadID: "thread",
        messages: input.messages,
        inlineImageResources: [:],
        remoteImages: true,
        darkMode: false
    )
    let cache = EmailDocumentRenderCache(countLimit: 4, totalCostLimit: 1_000_000)

    _ = await cache.document(for: input, assetKey: key)
    await cache.handleMemoryPressure(.warning)
    _ = await cache.document(for: input, assetKey: key)

    #expect(await cache.debugRenderCount() == 2)
}

@Test func renderedDocumentCostIncludesDeferredFrameInputs() {
    // Encoded documents cover only the shell and initially expanded frame.
    // Collapsed messages still retain their complete HTML until disclosure, so
    // omitting them makes the cache's byte budget ineffective on long threads.
    let messages = (0..<40).map {
        message(
            "m\($0)",
            body: String(repeating: "deferred-body-\($0)", count: 8_192),
            at: 1_780_000_000 + Int64($0)
        )
    }
    let document = EmailHTMLDocument.makeRendered(messages: messages)
    let encodedCost = document.encodedDocuments.values.reduce(0) { $0 + $1.count }
    let deferredBodyCost = document.deferredFrameDocuments.values.reduce(0) {
        $0 + $1.bodyHTML.utf8.count
    }

    #expect(document.deferredFrameDocuments.count == 39)
    #expect(
        EmailDocumentRenderCache.retainedCost(of: document) >= encodedCost + deferredBodyCost,
        "Every retained deferred body must contribute to render-cache eviction cost"
    )
}

@Test func readingPaneMetadataBuildsRenderInputsOncePerRevision() throws {
    let inlineAttachment = MessageAttachment(
        id: "inline-1",
        messageID: "m1",
        filename: "signature.png",
        mimeType: "image/png",
        sizeBytes: 1_024,
        contentID: "signature@example.test",
        inline: true
    )
    let downloadable = MessageAttachment(
        id: "file-1",
        messageID: "m1",
        filename: "report.pdf",
        mimeType: "application/pdf",
        sizeBytes: 2_048
    )
    let messages = [
        message(
            "m1",
            body: #"<img src="https://cdn.example.test/pixel.png"><img src="cid:signature@example.test">"#
        ),
    ]

    let metadata = ReadingPaneRenderMetadata.make(
        threadID: "t1",
        revision: 7,
        accountID: "account-1",
        messages: messages,
        fallbackHTML: "",
        attachmentsByMessageID: ["m1": [inlineAttachment, downloadable]]
    )

    #expect(metadata.threadID == "t1")
    #expect(metadata.revision == 7)
    #expect(metadata.containsRemoteImages)
    #expect(metadata.downloadableAttachments.map(\.id) == ["file-1"])
    #expect(
        metadata.inlineImageResources["m1"]?["signature@example.test"]?.attachmentID
            == "inline-1"
    )
    #expect(metadata.summaryMessage?.id == "m1")
    #expect(metadata.documentAssetKey(remoteImages: true, darkMode: false) != nil)
}

@Test func readingPaneMetadataKeepsAutosavedDraftOutOfTheConversation() {
    let received = message("received", body: "<p>Delivered</p>")
    let draft = message(
        "draft",
        sender: "Me",
        body: #"<p>Still writing</p><img src="https://tracker.example.test/pixel.png">"#,
        at: received.timestamp + 1,
        isDraft: true
    )
    let draftAttachment = MessageAttachment(
        id: "draft-file",
        messageID: draft.id,
        filename: "unfinished.txt",
        mimeType: "text/plain",
        sizeBytes: 12
    )

    let metadata = ReadingPaneRenderMetadata.make(
        threadID: "t1",
        revision: 8,
        accountID: "account-1",
        messages: [received, draft],
        fallbackHTML: "",
        attachmentsByMessageID: [draft.id: [draftAttachment]]
    )

    #expect(metadata.messages.map(\.id) == [received.id])
    #expect(metadata.summaryMessage?.id == received.id)
    #expect(metadata.attachmentsByMessageID[draft.id] == nil)
    #expect(metadata.downloadableAttachments.isEmpty)
    #expect(!metadata.containsRemoteImages)
}

@Test func readingPaneScopesWebViewHeightStateToTheBodyChild() throws {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let source = try String(
        contentsOf: testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/ReadingPaneView.swift"),
        encoding: .utf8
    )

    #expect(source.contains("private struct ReadingPaneEmailBody: View"))
    #expect(source.contains("ReadingPaneEmailBody("))
    let readingPaneStoredProperties = source
        .components(separatedBy: "struct ReadingPaneView: View")[safe: 1]?
        .components(separatedBy: "var body: some View")
        .first ?? ""
    #expect(!readingPaneStoredProperties.contains("@State private var bodyHeight"))
}

@Test func pathologicalLegalThreadKeeps131InlineImagesOutOfHTML() throws {
    var resourcesByMessage: [String: [String: EmailInlineImageResource]] = [:]
    let messages = (0..<28).map { messageIndex in
        let messageID = "legal-\(messageIndex)"
        let imageCount = messageIndex < 19 ? 5 : 4 // 131 resources total.
        var resources: [String: EmailInlineImageResource] = [:]
        var images = ""
        for imageIndex in 0..<imageCount {
            let contentID = "signature-\(messageIndex)-\(imageIndex)@legal.test"
            let attachment = MessageAttachment(
                id: "attachment-\(messageIndex)-\(imageIndex)",
                messageID: messageID,
                filename: "signature.png",
                mimeType: "image/png",
                sizeBytes: 1_000_000,
                contentID: contentID,
                inline: true
            )
            let resource = EmailInlineImageResource(
                accountID: "legal-account",
                attachment: attachment
            )
            #expect(resource != nil)
            if let resource {
                resources[contentID] = resource
            }
            // Repeated quoted signatures are the shape that previously
            // amplified into tens of megabytes of base64 document strings.
            images += #"<img src="cid:\#(contentID)">"#
        }
        resourcesByMessage[messageID] = resources
        return MailMessage(
            id: messageID,
            threadID: "legal-thread",
            senderName: "Counsel \(messageIndex)",
            senderEmail: "counsel\(messageIndex)@legal.test",
            subject: "RE: Agreement",
            timestamp: 1_780_000_000 + Int64(messageIndex),
            bodyHTML: "<p>Current reply \(messageIndex)</p><blockquote>\(images)</blockquote>",
            bodyText: "Current reply \(messageIndex)"
        )
    }

    let rendered = EmailHTMLDocument.makeRendered(
        messages: messages,
        inlineImageResources: resourcesByMessage
    )
    let encodedByteCount = rendered.encodedDocuments.values.reduce(0) { $0 + $1.count }

    #expect(rendered.inlineImageResources.count == 131)
    #expect(rendered.frameDocuments.count == 1)
    #expect(rendered.deferredFrameDocuments.count == 27)
    #expect(encodedByteCount < 1_000_000)
    #expect(!rendered.encodedDocuments.values.contains { data in
        String(decoding: data, as: UTF8.self).contains("base64")
    })
    #expect(rendered.parentHTML.components(separatedBy: " src=\"").count - 1 == 1)
    #expect(rendered.parentHTML.components(separatedBy: " data-src=\"").count - 1 == 27)
}

@Test func renderedDocumentPreencodesOnlyInitiallyVisibleSchemePayloads() {
    let rendered = EmailHTMLDocument.makeRendered(messages: [
        message("m1", body: "<p>One &amp; two</p>"),
        message("m2", body: "<p>Unicode: שלום</p>"),
    ])

    #expect(rendered.encodedDocuments[rendered.entryURL.path] == Data(rendered.parentHTML.utf8))
    for (path, html) in rendered.frameDocuments {
        #expect(rendered.encodedDocuments[path] == Data(html.utf8))
    }
    #expect(rendered.encodedDocuments.count == rendered.frameDocuments.count + 1)
    #expect(rendered.frameDocuments.count == 1)
    #expect(rendered.deferredFrameDocuments.count == 1)
    #expect(rendered.deferredFrameDocuments.keys.allSatisfy {
        rendered.encodedDocuments[$0] == nil
    })
}

@Test func threadDocumentExposesOnlyTrustedHostChromeForPersistentUpdates() throws {
    let rendered = EmailHTMLDocument.makeRendered(messages: [
        message("m1", body: "<script>hostile()</script><p>Body</p>"),
    ])
    let update = try #require(rendered.hostUpdate)

    #expect(rendered.parentHTML.contains("data-zenmail-dynamic-style"))
    #expect(update.bodyHTML.contains("class=\"zen-msg zen-msg-latest\""))
    #expect(update.bodyHTML.contains("<header class=\"zen-msg-header\">"))
    #expect(!update.bodyHTML.contains("<details class=\"zen-msg zen-msg-latest"))
    #expect(update.bodyHTML.contains("class=\"zen-msg-frame\""))
    #expect(!update.bodyHTML.contains("hostile()"))
    #expect(rendered.frameDocuments.values.contains { $0.contains("hostile()") })
}
