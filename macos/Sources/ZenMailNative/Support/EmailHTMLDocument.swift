// SPDX-License-Identifier: MIT

// Builds the app-owned HTML documents that WebKit displays for single messages and
// threads. Message bodies must already be sanitized by the mail engine; this layer adds
// CSP isolation, rendering policy, dark-mode treatment, card chrome, and scheme URLs.

import CryptoKit
import Foundation

enum EmailHTMLDocument {
    static let renderingScheme = "zenmail-render"

    /// Trusted app-owned host chrome that can replace a committed thread shell
    /// without navigating the reusable WKWebView. Hostile message bodies remain
    /// isolated in the separately registered frame documents.
    struct HostUpdate: Equatable, Sendable {
        let bodyHTML: String
        let css: String
        let darkMode: Bool
    }

    /// Immutable work needed to build one isolated message frame. Collapsed
    /// messages keep this cheap descriptor until WebKit requests their frame;
    /// quoted history therefore remains complete without blocking thread open.
    struct FrameDocumentInput: Equatable, Sendable {
        let bodyHTML: String
        let cidURLs: [String: String]
        let remoteImages: Bool
        let darkMode: Bool

        func renderedData() -> Data {
            let rewritten = MailCIDImageRewriter.rewrite(bodyHTML, cidURLs: cidURLs)
            let html = MailFrameFormatter.document(
                bodyHTML: rewritten,
                remoteImages: remoteImages,
                darkMode: darkMode,
                optimizeThreadQuotedHistory: true,
                isThreadCard: true
            )
            return Data(html.utf8)
        }
    }

    struct RenderedDocument: Equatable, Sendable {
        let parentHTML: String
        /// Only frames visible on initial presentation are encoded eagerly.
        let frameDocuments: [String: String]
        /// Collapsed frames are built and cached by the URL scheme handler
        /// when their message disclosure opens.
        let deferredFrameDocuments: [String: FrameDocumentInput]
        /// Binary resources are served separately by `WKURLSchemeHandler`.
        /// Keeping descriptors here avoids copying their bytes into HTML.
        let inlineImageResources: [String: EmailInlineImageResource]
        let entryPath: String
        let threadID: MailThread.ID?
        /// Immutable message ids accepted by app-owned WebKit action chrome.
        /// The native bridge rejects any id outside this committed set.
        let messageIDs: Set<MailMessage.ID>
        /// Downloadable attachment ids accepted by app-owned WebKit chrome,
        /// scoped to their owning message.
        let attachmentIDsByMessageID: [MailMessage.ID: Set<MessageAttachment.ID>]
        let hostUpdate: HostUpdate?
        /// UTF-8 payloads prepared alongside HTML construction. The render
        /// cache builds documents off the main actor, so WebKit registration
        /// never transcodes a large thread during the click frame.
        let encodedDocuments: [String: Data]

        init(
            parentHTML: String,
            frameDocuments: [String: String],
            deferredFrameDocuments: [String: FrameDocumentInput] = [:],
            inlineImageResources: [String: EmailInlineImageResource] = [:],
            entryPath: String,
            threadID: MailThread.ID? = nil,
            messageIDs: Set<MailMessage.ID> = [],
            attachmentIDsByMessageID: [MailMessage.ID: Set<MessageAttachment.ID>] = [:],
            hostUpdate: HostUpdate? = nil
        ) {
            self.parentHTML = parentHTML
            self.frameDocuments = frameDocuments
            self.deferredFrameDocuments = deferredFrameDocuments
            self.inlineImageResources = inlineImageResources
            self.entryPath = entryPath
            self.threadID = threadID
            self.messageIDs = messageIDs
            self.attachmentIDsByMessageID = attachmentIDsByMessageID
            self.hostUpdate = hostUpdate
            var encoded = frameDocuments.mapValues { Data($0.utf8) }
            encoded[EmailHTMLDocument.threadDocumentPath(entryPath: entryPath)] = Data(parentHTML.utf8)
            encodedDocuments = encoded
        }

        var entryURL: URL {
            EmailHTMLDocument.renderURL(path: EmailHTMLDocument.threadDocumentPath(entryPath: entryPath))
        }

        var framePaths: Set<String> {
            Set(frameDocuments.keys).union(deferredFrameDocuments.keys)
        }
    }

    /// Wraps a (pre-sanitized) email body for display.
    ///
    /// Two rendering modes, chosen per email:
    /// - **Adaptive** — for color-neutral bodies (plain personal mail that never
    ///   declares its own colors): text and links follow the app's light/dark
    ///   appearance on a transparent canvas.
    /// - **Author-styled card** — for emails that declare colors (newsletters,
    ///   receipts). Author-styled HTML is designed against white, so in light
    ///   mode it renders on a white card. In dark mode, it stays light-safe
    ///   until the isolated WebKit appearance policy commits its final palette.
    static func make(bodyHTML: String, remoteImages: Bool = true, darkMode: Bool = false) -> String {
        isColorNeutral(bodyHTML)
            ? adaptive(bodyHTML, remoteImages: remoteImages, darkMode: darkMode)
            : authorStyledCard(bodyHTML, remoteImages: remoteImages, darkMode: darkMode)
    }

    /// True when the body never declares its own colors, so it is safe to
    /// restyle for dark mode without breaking author-intended contrast.
    static func isColorNeutral(_ html: String) -> Bool {
        MailFrameFormatter.isColorNeutral(html)
    }

    private static func adaptive(_ bodyHTML: String, remoteImages: Bool, darkMode: Bool) -> String {
        document(
            css: adaptiveCanvasCSS + MailFrameFormatter.quotedHistoryCSS,
            bodyHTML: MailFrameFormatter.collapseQuotedHistory(in: bodyHTML),
            remoteImages: remoteImages,
            canvasClass: "zen-email-canvas",
            darkMode: darkMode
        )
    }

    private static func authorStyledCard(_ bodyHTML: String, remoteImages: Bool, darkMode: Bool) -> String {
        return document(
            css: styledCanvasCSS + MailFrameFormatter.quotedHistoryCSS,
            bodyHTML: MailFrameFormatter.collapseQuotedHistory(in: bodyHTML),
            remoteImages: remoteImages,
            canvasClass: "zen-email-canvas zen-email-author-styled",
            darkMode: darkMode,
            pendingDarkAppearance: darkMode
        )
    }

    /// Builds the expanded reply quote from HTML already sanitized by the mail
    /// engine. The outer reply quote is intentionally preserved rather than
    /// collapsed, and remote image schemes stay absent from its CSP so opening
    /// the disclosure cannot trigger a second tracking request.
    static func makeRenderedQuote(
        bodyHTML: String,
        inlineImageResources: [String: EmailInlineImageResource],
        darkMode: Bool
    ) -> RenderedDocument {
        let resources = normalizedResources(inlineImageResources)
        let entryPath = renderedEntryPath(seed: [
            "reply-quote",
            "remote-images-blocked",
            darkMode ? "dark" : "light",
            bodyHTML,
            inlineResourcesFingerprint(["quote": resources]),
        ].joined(separator: "\n"))
        var registeredResources: [String: EmailInlineImageResource] = [:]
        var resourceURLs: [String: String] = [:]
        for (resourceIndex, contentID) in resources.keys.sorted().enumerated() {
            guard let resource = resources[contentID] else { continue }
            let path = inlineImageResourcePath(
                entryPath: entryPath,
                frameID: "quote",
                resourceID: "\(resourceIndex)"
            )
            registeredResources[path] = resource
            resourceURLs[contentID] = renderURL(path: path).absoluteString
        }
        let rewritten = MailCIDImageRewriter.rewrite(bodyHTML, cidURLs: resourceURLs)
        let html = MailFrameFormatter.document(
            bodyHTML: rewritten,
            remoteImages: false,
            darkMode: darkMode,
            quotedHistory: .preserve
        )
        return RenderedDocument(
            parentHTML: html,
            frameDocuments: [:],
            inlineImageResources: registeredResources,
            entryPath: entryPath
        )
    }

    // MARK: - Thread document (per-message cards)

    /// Render a whole thread as per-message cards: sender header + snippet per
    /// card, the latest message expanded, and the middle history behind a
    /// native disclosure count for long threads. Message bodies are served as
    /// isolated frame documents from the app-owned rendering scheme.
    static func makeRendered(
        messages: [MailMessage],
        fallbackHTML: String = "",
        messageAvatars: [String: String] = [:],
        inlineImageResources: [String: [String: EmailInlineImageResource]] = [:],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:],
        remoteImages: Bool = true,
        darkMode: Bool = false,
        pendingSendStates: [PendingSendRenderState] = [],
        currentUserEmail: String? = nil
    ) -> RenderedDocument {
        guard !messages.isEmpty else {
            return makeRendered(bodyHTML: fallbackHTML, remoteImages: remoteImages, darkMode: darkMode)
        }

        let joined = messages.map(\.bodyHTML).joined()
        let entryPath = renderCacheIdentifier(
            messages: messages,
            fallbackHTML: fallbackHTML,
            messageAvatars: messageAvatars,
            inlineImageResources: inlineImageResources,
            attachmentsByMessageID: attachmentsByMessageID,
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingSendStates: pendingSendStates,
            currentUserEmail: currentUserEmail
        )

        var frameDocuments: [String: String] = [:]
        var deferredFrameDocuments: [String: FrameDocumentInput] = [:]
        var registeredResources: [String: EmailInlineImageResource] = [:]
        let pendingSendStatesByMessageID = Dictionary(
            uniqueKeysWithValues: pendingSendStates.map { ($0.messageID, $0) }
        )
        let cards = messages.enumerated().map { index, message in
            let avatar = message.senderEmail.flatMap { messageAvatars[$0.lowercased()] }
            let framePath = frameDocumentPath(entryPath: entryPath, frameID: "\(index)")
            let resources = normalizedResources(inlineImageResources[message.id] ?? [:])
            var resourceURLs: [String: String] = [:]
            for (resourceIndex, contentID) in resources.keys.sorted().enumerated() {
                guard let resource = resources[contentID] else { continue }
                let path = inlineImageResourcePath(
                    entryPath: entryPath,
                    frameID: "\(index)",
                    resourceID: "\(resourceIndex)"
                )
                registeredResources[path] = resource
                resourceURLs[contentID] = renderURL(path: path).absoluteString
            }
            let frameInput = FrameDocumentInput(
                bodyHTML: message.bodyHTML,
                cidURLs: resourceURLs,
                remoteImages: remoteImages,
                darkMode: darkMode
            )
            if index == messages.count - 1 {
                frameDocuments[framePath] = String(
                    decoding: frameInput.renderedData(),
                    as: UTF8.self
                )
            } else {
                deferredFrameDocuments[framePath] = frameInput
            }
            return card(
                message,
                isLatest: index == messages.count - 1,
                avatarURI: avatar,
                bodyMarkup: frameMarkup(
                    url: renderURL(path: framePath),
                    loadEagerly: index == messages.count - 1
                ),
                attachments: attachmentsByMessageID[message.id, default: []].filter { !$0.inline },
                pendingSendState: pendingSendStatesByMessageID[message.id],
                currentUserEmail: currentUserEmail
            )
        }
        let body = assembleWithHistoryGroup(cards)
        let css = isColorNeutral(joined) ? adaptiveCanvasCSS + cardChromeCSS : styledCanvasCSS + cardChromeCSS
        return RenderedDocument(
            parentHTML: document(
                css: css,
                rawBody: body,
                remoteImages: remoteImages,
                frameSource: "\(renderingScheme):",
                darkMode: darkMode
            ),
            frameDocuments: frameDocuments,
            deferredFrameDocuments: deferredFrameDocuments,
            inlineImageResources: registeredResources,
            entryPath: entryPath,
            threadID: messages.first?.threadID,
            messageIDs: Set(messages.map(\.id)),
            attachmentIDsByMessageID: Dictionary(uniqueKeysWithValues: messages.map { message in
                (
                    message.id,
                    Set(
                        attachmentsByMessageID[message.id, default: []]
                            .filter { !$0.inline }
                            .map(\.id)
                    )
                )
            }),
            hostUpdate: HostUpdate(bodyHTML: body, css: css, darkMode: darkMode)
        )
    }

    static func makeRendered(bodyHTML: String, remoteImages: Bool = true, darkMode: Bool = false) -> RenderedDocument {
        RenderedDocument(
            parentHTML: make(bodyHTML: bodyHTML, remoteImages: remoteImages, darkMode: darkMode),
            frameDocuments: [:],
            entryPath: renderedEntryPath(seed: [
                "single",
                remoteImages ? "remote" : "blocked",
                darkMode ? "dark" : "light",
                bodyHTML,
            ].joined(separator: "\n"))
        )
    }

    /// Stable identity for every input that can change the scheme-served
    /// document. The render cache computes this away from the main actor, then
    /// uses it to skip HTML reconstruction when a user revisits a warm thread.
    static func renderCacheIdentifier(
        messages: [MailMessage],
        fallbackHTML: String = "",
        messageAvatars: [String: String] = [:],
        inlineImageResources: [String: [String: EmailInlineImageResource]] = [:],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:],
        remoteImages: Bool = true,
        darkMode: Bool = false,
        pendingSendStates: [PendingSendRenderState] = [],
        currentUserEmail: String? = nil
    ) -> String {
        guard !messages.isEmpty else {
            return renderedEntryPath(seed: [
                "single",
                remoteImages ? "remote" : "blocked",
                darkMode ? "dark" : "light",
                fallbackHTML,
            ].joined(separator: "\n"))
        }
        return renderedEntryPath(seed: [
            "thread",
            remoteImages ? "remote" : "blocked",
            darkMode ? "dark" : "light",
            messageFingerprint(messages),
            stringMapFingerprint(messageAvatars),
            inlineResourcesFingerprint(inlineImageResources),
            attachmentFingerprint(attachmentsByMessageID),
            pendingSendStates.map(\.cacheFingerprint).joined(separator: "\u{1e}"),
            currentUserEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "",
        ].joined(separator: "\n"))
    }

    /// Thread shape: first, penultimate, and latest stay visible; the middle
    /// collapses behind a count button.
    private static func assembleWithHistoryGroup(_ cards: [String]) -> String {
        guard cards.count > 4 else { return cards.joined() }
        let hidden = cards[1...(cards.count - 3)]
        return cards[0]
            + """
            <details class="history-group"><summary class="history-disclosure">\
            <span class="history-divider" aria-hidden="true"></span>\
            <span class="history-count-btn"><span class="history-show">Show</span><span class="history-hide">Hide</span> \
            \(hidden.count) messages</span>\
            <span class="history-divider" aria-hidden="true"></span></summary>\
            <div class="collapsed-history">\(hidden.joined())</div></details>
            """
            + cards.suffix(2).joined()
    }

    private static func card(
        _ message: MailMessage,
        isLatest: Bool,
        avatarURI: String? = nil,
        bodyMarkup: String,
        attachments: [MessageAttachment] = [],
        pendingSendState: PendingSendRenderState? = nil,
        currentUserEmail: String? = nil
    ) -> String {
        let name = escape(message.senderName ?? message.senderEmail ?? "Unknown")
        let email = escape(message.senderEmail ?? "")
        let initial = escape(String(name.prefix(1)).uppercased())
        let sentAt = Date(timeIntervalSince1970: TimeInterval(message.timestamp))
        let date = escape(messageDate(sentAt))
        let titleDate = escape(sentAt.formatted(date: .abbreviated, time: .shortened))
        let recipients = escape(recipientLine(for: message, currentUserEmail: currentUserEmail))
        let paperclip = attachments.isEmpty ? "" : """
        <svg class="zen-has-file" viewBox="0 0 20 20" role="img" aria-label="Has attachments"><path d="m6 11 6-6a2 2 0 0 1 3 3l-8 8a3.5 3.5 0 0 1-5-5l8-8a5 5 0 0 1 7 7l-7 7"/></svg>
        """
        let envelopeDetailsID = envelopeDetailsID(for: message.id)
        let envelopeDetails = envelopeDetailsMarkup(
            for: message,
            id: envelopeDetailsID,
            sentAt: sentAt
        )
        let snippet = escape(messagePreview(message.bodyText))
        // Same email-seeded hue as the row/list avatars, so a sender keeps one
        // colour across every surface.
        let seed = (message.senderEmail?.isEmpty == false) ? message.senderEmail! : name
        let avatarColor = AvatarColor.hex(for: seed)
        let avatar = avatarMarkup(uri: avatarURI, initial: initial, fallbackColor: avatarColor)
        let trailingChrome: String
        if let pendingSendState {
            trailingChrome = pendingSendStatusMarkup(pendingSendState)
        } else {
            trailingChrome = """
            <span class="zen-msg-trailing">\(paperclip)\
            <span class="zen-date" title="\(titleDate)">\(date)</span>\
            \(messageActionsMarkup(for: message))\
            </span>
            """
        }
        let element = isLatest ? "article" : "details"
        let headerElement = isLatest ? "header" : "summary"
        let latestClass = isLatest ? " zen-msg-latest" : ""
        let latestAccessibility = isLatest ? #" aria-label="Latest message""# : ""
        let pendingClass = pendingSendState == nil ? "" : " zen-msg-pending zen-msg-arrival"
        return """
        <\(element) class="zen-msg\(latestClass)\(pendingClass)" data-message-id="\(escapeAttribute(message.id))" data-sender-email="\(escapeAttribute(email.lowercased()))"\(latestAccessibility)>\
        <\(headerElement) class="zen-msg-header">\
        \(avatar)\
        <span class="zen-msg-meta">\
        <bdi class="zen-sender" dir="auto">\(name)</bdi>\
        <button class="zen-recipient-toggle" type="button" aria-expanded="false" aria-controls="\(envelopeDetailsID)">\
        <bdi dir="auto">to \(recipients)</bdi><span class="zen-disclosure" aria-hidden="true">&#9662;</span></button>\
        <bdi class="zen-snippet" dir="auto">\(snippet)</bdi>\
        </span>\
        \(trailingChrome)\
        </\(headerElement)>\
        \(envelopeDetails)\
        <div class="zen-msg-body">\(bodyMarkup)</div>\
        \(attachmentMarkup(attachments))\
        \(inlineReplySlotMarkup(for: message))\
        </\(element)>
        """
    }

    private static func attachmentMarkup(_ attachments: [MessageAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        let chips = attachments.map { attachment in
            let filename = escape(attachment.filename)
            let filenameAttribute = escapeAttribute(attachment.filename)
            let detailAttribute = escapeAttribute(attachment.detailLabel)
            let attachmentID = escapeAttribute(attachment.id)
            return """
            <span class="zen-attachment-chip">\
            <button class="zen-attachment-open" type="button" data-zen-action="open-attachment" data-zen-attachment-id="\(attachmentID)" aria-label="Open \(filenameAttribute)" title="\(filenameAttribute) · \(detailAttribute)">\
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M7.2 10.8 12.8 5.2a3 3 0 0 1 4.2 4.2l-7.1 7.1a5 5 0 0 1-7.1-7.1l7-7"></path></svg>\
            <span class="zen-file"><span class="zen-attachment-name">\(filename)</span><span class="zen-file-size">\(detailAttribute)</span></span>\
            </button>\
            <button class="zen-attachment-save" type="button" data-zen-action="save-attachment" data-zen-attachment-id="\(attachmentID)" aria-label="Save \(filenameAttribute) to Downloads" title="Save to Downloads">\
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 2.8v9.4"></path><path d="m6.6 9 3.4 3.4L13.4 9"></path><path d="M3.5 16.2h13"></path></svg>\
            </button>\
            </span>
            """
        }.joined()
        return #"<div class="zen-msg-attachments" aria-label="Attachments">\#(chips)</div>"#
    }

    private static func pendingSendStatusMarkup(_ pending: PendingSendRenderState) -> String {
        let totalSeconds = max(
            0,
            Int(ceil(
                Double(pending.executeAfterMilliseconds - pending.createdAtMilliseconds) / 1_000
            ))
        )
        let label: String
        switch pending.phase {
        case .scheduling:
            label = "Preparing…"
        case .undoable:
            label = "Sending in \(totalSeconds)s"
        case .dispatching:
            label = "Sending…"
        case .awaitingConfirmation:
            label = "Sent"
        }
        let undo = pending.canUndo
            ? """
            <button class="zen-pending-undo" type="button" data-zen-action="undo-send" aria-label="Undo sending this message" title="Undo send">Undo</button>
            """
            : ""
        return """
        <span class="zen-pending-send" data-zen-pending-send data-created-at-ms="\(pending.createdAtMilliseconds)" data-execute-after-ms="\(pending.executeAfterMilliseconds)" data-phase="\(pending.phaseValue)">\
        <span class="zen-pending-glyph" aria-hidden="true">\
        <svg class="zen-pending-ring" viewBox="0 0 24 24">\
        <circle class="zen-pending-ring-track" cx="12" cy="12" r="9"></circle>\
        <circle class="zen-pending-ring-progress" cx="12" cy="12" r="9" pathLength="1"></circle>\
        </svg>\
        <span class="zen-pending-count" data-zen-pending-count>\(totalSeconds)</span>\
        <svg class="zen-pending-plane" viewBox="0 0 20 20"><path d="M3 9.2 16.8 3.4l-5.7 13.3-2.2-5.4L3 9.2Z"></path><path d="m8.9 11.3 7.9-7.9"></path></svg>\
        <svg class="zen-pending-check" viewBox="0 0 20 20"><path d="m4.5 10.2 3.4 3.4 7.7-7.8"></path></svg>\
        </span>\
        <span class="zen-pending-label" data-zen-pending-label>\(escape(label))</span>\
        \(undo)\
        </span>
        """
    }

    private static func frameMarkup(url: URL, loadEagerly: Bool) -> String {
        let escapedURL = escapeAttribute(url.absoluteString)
        if loadEagerly {
            return """
            <iframe class="zen-msg-frame" aria-label="Message body" src="\(escapedURL)" loading="eager" referrerpolicy="no-referrer"></iframe>
            """
        }
        return """
        <iframe class="zen-msg-frame" aria-label="Message body" data-src="\(escapedURL)" loading="lazy" referrerpolicy="no-referrer"></iframe>
        """
    }

    private static func avatarMarkup(uri: String?, initial: String, fallbackColor: String) -> String {
        guard let uri, !uri.isEmpty else {
            return """
            <span class="zen-avatar" aria-hidden="true" data-initial="\(escapeAttribute(initial))" data-fallback-color="\(escapeAttribute(fallbackColor))" style="background: \(fallbackColor); color: #fff">\(initial)</span>
            """
        }
        return """
        <span class="zen-avatar has-img" aria-hidden="true" data-initial="\(escapeAttribute(initial))" data-fallback-color="\(escapeAttribute(fallbackColor))">\
        <img class="zen-avatar-img" src="\(escapeAttribute(uri))" alt="">\
        </span>
        """
    }

    private static func recipientLine(for message: MailMessage, currentUserEmail: String?) -> String {
        var seen = Set<String>()
        let recipients = message.recipients
            .filter { $0.kind == "to" || $0.kind == "cc" }
            .compactMap { recipient -> String? in
                let identity = recipient.email
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let fallbackIdentity = recipient.name?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() ?? ""
                let key = identity.isEmpty ? fallbackIdentity : identity
                guard !key.isEmpty, seen.insert(key).inserted else { return nil }
                return conversationName(
                    name: recipient.name,
                    email: recipient.email,
                    currentUserEmail: currentUserEmail
                )
            }
        return conversationList(recipients)
    }

    private static func conversationName(
        name: String?,
        email: String?,
        currentUserEmail: String?
    ) -> String {
        let normalizedEmail = email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedCurrentUserEmail = currentUserEmail?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let normalizedEmail,
           !normalizedEmail.isEmpty,
           normalizedEmail == normalizedCurrentUserEmail {
            return "Me"
        }

        let display = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if display?.caseInsensitiveCompare("me") == .orderedSame {
            return "Me"
        }
        let fallback = display?.isEmpty == false ? display! : (email ?? "Unknown")
        guard !fallback.contains("@") else { return fallback }
        let first = ThreadParticipantSummary.compactNames(from: [fallback]).first ?? fallback
        return first.caseInsensitiveCompare("me") == .orderedSame ? "Me" : first
    }

    private static func conversationList(_ names: [String]) -> String {
        switch names.count {
        case 0:
            return "undisclosed recipients"
        case 1:
            return names[0]
        case 2:
            return names.joined(separator: " & ")
        default:
            return names.dropLast().joined(separator: ", ") + " & " + names.last!
        }
    }

    private static func envelopeDetailsID(for messageID: String) -> String {
        let digest = SHA256.hash(data: Data(messageID.utf8))
        return "zen-envelope-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func envelopeDetailsMarkup(
        for message: MailMessage,
        id: String,
        sentAt: Date
    ) -> String {
        var rows = [
            envelopeRow(
                label: "from",
                recipients: [
                    MessageRecipient(
                        name: message.senderName,
                        email: message.senderEmail ?? "",
                        kind: "from"
                    ),
                ]
            ),
            envelopeRow(
                label: "to",
                recipients: message.recipients.filter { $0.kind == "to" }
            ),
        ]
        let cc = message.recipients.filter { $0.kind == "cc" }
        if !cc.isEmpty {
            rows.append(envelopeRow(label: "cc", recipients: cc))
        }
        let bcc = message.recipients.filter { $0.kind == "bcc" }
        if !bcc.isEmpty {
            rows.append(envelopeRow(label: "bcc", recipients: bcc))
        }
        rows.append(
            """
            <div class="zen-envelope-row"><dt>date</dt><dd><bdi dir="auto">\(escape(sentAt.formatted(date: .abbreviated, time: .shortened)))</bdi></dd></div>
            """
        )
        rows.append(
            """
            <div class="zen-envelope-row"><dt>subject</dt><dd><bdi dir="auto">\(escape(message.subject))</bdi></dd></div>
            """
        )
        return """
        <dl class="zen-envelope-details" id="\(id)" hidden>\(rows.joined())</dl>
        """
    }

    private static func envelopeRow(label: String, recipients: [MessageRecipient]) -> String {
        let mailboxes = recipients
            .filter { !$0.email.isEmpty }
            .map(mailboxMarkup)
            .joined(separator: ", ")
        let value = mailboxes.isEmpty ? "—" : mailboxes
        return """
        <div class="zen-envelope-row"><dt>\(escape(label))</dt><dd>\(value)</dd></div>
        """
    }

    private static func mailboxMarkup(_ recipient: MessageRecipient) -> String {
        let email = escape(recipient.email)
        let name = recipient.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else {
            return "<bdi dir=\"auto\">\(email)</bdi>"
        }
        return "<bdi dir=\"auto\">\(escape(name))</bdi> <bdi dir=\"auto\">&lt;\(email)&gt;</bdi>"
    }

    private static func messageActionsMarkup(for message: MailMessage) -> String {
        guard !PendingSendMessageProjection.isProjection(message) else { return "" }
        let target = escapeAttribute(message.senderName ?? message.senderEmail ?? "sender")
        return """
        <span class="zen-message-actions">\
        <button class="zen-message-action zen-message-reply" type="button" data-zen-action="reply" aria-label="Reply to \(target)" title="Reply">\
        <svg aria-hidden="true" viewBox="0 0 20 20"><path d="M8.2 5.2 3.8 9.6l4.4 4.4M4.3 9.6h6.1c3.1 0 5.1 1.6 5.8 4.7" /></svg></button>\
        <span class="zen-message-menu-wrap">\
        <button class="zen-message-action zen-message-menu-toggle" type="button" aria-label="More message actions" aria-expanded="false" title="More">&#8942;</button>\
        <span class="zen-message-menu" role="menu" hidden>\
        <button type="button" role="menuitem" data-zen-action="reply-all">Reply all</button>\
        <button type="button" role="menuitem" data-zen-action="forward">Forward</button>\
        </span>\
        </span>\
        </span>
        """
    }

    /// A native rich editor is overlaid on this trusted, app-owned slot. The
    /// slot reserves layout beneath its exact message while remaining inert
    /// until native state activates it. A collapsed draft reuses the same slot
    /// as a small, actionable continuation row.
    private static func inlineReplySlotMarkup(for message: MailMessage) -> String {
        guard !PendingSendMessageProjection.isProjection(message) else { return "" }
        return """
        <div class="zen-inline-reply-slot" data-zen-inline-reply-slot data-message-id="\(escapeAttribute(message.id))">\
        <button class="zen-inline-draft" type="button" data-zen-action="resume-draft" aria-label="Resume draft">\
        <span class="zen-inline-draft-title"></span>\
        <span class="zen-inline-draft-preview"></span>\
        </button>\
        </div>
        """
    }

    /// A collapsed row describes only the authored reply, never the recursively
    /// quoted thread that follows it. This stays a bounded string transform so
    /// collapsed chrome does not reparse large legal threads.
    private static func messagePreview(_ bodyText: String?) -> String {
        guard var preview = bodyText, !preview.isEmpty else { return "" }
        let patterns = [
            #"(?i)\bOn\s.{1,280}?\bwrote:"#,
            #"(?i)(?:^|[\r\n])\s*(?:From|Sent|To|Subject):"#,
            #"(?i)-{2,}\s*Original Message\s*-{2,}"#,
            #"(?i)\b(?:Regards|Best|Sincerely),?\s"#,
            #"(?:בתאריך|ביום)\s.{1,280}?(?:כתב|כתבה|נכתב):"#,
        ]
        for pattern in patterns {
            guard let range = preview.range(
                of: pattern,
                options: [.regularExpression, .caseInsensitive]
            ), preview.distance(from: preview.startIndex, to: range.lowerBound) > 12
            else { continue }
            preview = String(preview[..<range.lowerBound])
        }
        let normalized = preview
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(normalized.prefix(150))
    }

    static func messageDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today at \(date.formatted(date: .omitted, time: .shortened))"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday at \(date.formatted(date: .omitted, time: .shortened))"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Chrome for the message cards — follows the app appearance in both modes.
    private static let cardChromeCSS = """
    :root[data-zenmail-dark-mode="true"] { --zen-secondary-label-color: #acacb4; }
    html, body { background: var(--zen-email-bg); }
    .zen-msg { position: relative; }
    .zen-msg:not(.zen-msg-latest)::after {
      content: ""; position: absolute; left: 12px; right: 12px; bottom: 0;
      height: 1px; background: var(--zen-separator-color); pointer-events: none;
    }
    .zen-msg > summary { list-style: none; }
    .zen-msg > summary::-webkit-details-marker { display: none; }
    .zen-msg-header {
      display: flex; align-items: center; gap: 11px;
      position: relative;
      min-height: 66px; box-sizing: border-box;
      padding: 6px 12px; cursor: pointer; user-select: none;
    }
    .zen-msg-latest > .zen-msg-header { cursor: default; }
    .zen-avatar {
      flex: none; width: 36px; height: 36px; border-radius: 50%;
      display: inline-flex; align-items: center; justify-content: center;
      font-size: 12px; font-weight: 700;
      background: rgba(127,127,127,0.14);
      color: var(--zen-label-color);
    }
    .zen-avatar.has-img {
      overflow: hidden;
      box-sizing: border-box;
      background: Canvas;
    }
    .zen-avatar-img {
      width: 100%;
      height: 100%;
      object-fit: contain;
      display: block;
      background: Canvas;
    }
    .zen-msg-meta { min-width: 0; display: flex; flex-direction: column; flex: 1; }
    .zen-sender, .zen-snippet, .zen-recipient-toggle bdi {
      min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    }
    .zen-sender { font-size: 14px; font-weight: 600; color: var(--zen-label-color); }
    .zen-date, .zen-snippet, .zen-recipient-toggle {
      font-size: 12px; color: var(--zen-secondary-label-color);
    }
    .zen-recipient-toggle {
      align-self: flex-start; max-width: 100%; padding: 0; margin: 0; border: 0;
      display: inline-flex; align-items: center; gap: 4px;
      font-family: inherit; line-height: 1.5; background: transparent; cursor: pointer;
    }
    .zen-recipient-toggle:hover, .zen-recipient-toggle[aria-expanded="true"] { color: var(--zen-label-color); }
    .zen-disclosure { font-size: 10px; }
    .zen-recipient-toggle[aria-expanded="true"] .zen-disclosure { transform: rotate(180deg); }
    .zen-msg-trailing { flex: none; display: flex; align-items: center; gap: 9px; }
    .zen-date { white-space: nowrap; font-variant-numeric: tabular-nums; }
    .zen-has-file {
      fill: none; stroke: var(--zen-secondary-label-color); stroke-width: 1.6;
      stroke-linecap: round; width: 14px; height: 14px;
    }
    .zen-message-actions { display: inline-flex; align-items: center; gap: 2px; }
    details.zen-msg:not([open]) .zen-msg-header { min-height: 45px; border-radius: 7px; }
    details.zen-msg > summary:hover { background: rgba(127,127,127,0.06); }
    details.zen-msg:not([open]) .zen-avatar { width: 24px; height: 24px; font-size: 10px; }
    details.zen-msg:not([open]) .zen-msg-meta { flex-direction: row; align-items: center; gap: 14px; }
    details.zen-msg:not([open]) .zen-sender { flex: none; max-width: 50%; font-size: 13px; }
    details.zen-msg:not([open]) .zen-snippet { font-size: 13px; }
    details.zen-msg:not([open]) .zen-message-actions,
    .zen-msg[open] .zen-has-file, .zen-msg-latest .zen-has-file { display: none; }
    @media (max-width: 470px) {
      .zen-msg-trailing { flex-direction: column; align-items: flex-end; gap: 0; }
      details.zen-msg:not([open]) .zen-msg-trailing { flex-direction: row; gap: 4px; }
      details.zen-msg:not([open]) .zen-sender { max-width: 80%; }
    }
    .zen-pending-send {
      --zen-send-progress: 1;
      flex: none; align-self: flex-start;
      min-height: 30px; box-sizing: border-box; margin-top: -3px; padding: 3px 9px 3px 4px;
      display: inline-flex; align-items: center; gap: 7px;
      border: 1px solid var(--zen-separator-color); border-radius: 999px;
      color: var(--zen-secondary-label-color); background: rgba(127,127,127,0.065);
      font-size: 12px; font-weight: 600; line-height: 1; white-space: nowrap;
      cursor: default;
    }
    .zen-msg-latest .zen-pending-send { align-self: center; margin-top: 0; }
    .zen-pending-glyph {
      position: relative; width: 22px; height: 22px; flex: none;
      display: inline-flex; align-items: center; justify-content: center;
    }
    .zen-pending-ring {
      position: absolute; inset: 0; width: 22px; height: 22px;
      overflow: visible; transform: rotate(-90deg);
    }
    .zen-pending-ring circle {
      fill: none; stroke-width: 2; vector-effect: non-scaling-stroke;
    }
    .zen-pending-ring-track { stroke: var(--zen-separator-color); }
    .zen-pending-ring-progress {
      stroke: var(--zen-secondary-label-color); stroke-linecap: round;
      stroke-dasharray: 1; stroke-dashoffset: calc(1 - var(--zen-send-progress));
    }
    .zen-pending-count {
      position: relative; z-index: 1;
      color: var(--zen-secondary-label-color);
      font: 700 8px/1 ui-monospace, SFMono-Regular, Menlo, monospace;
      font-variant-numeric: tabular-nums;
    }
    .zen-pending-plane, .zen-pending-check {
      display: none; width: 14px; height: 14px;
      fill: none; stroke: currentColor; stroke-width: 1.7;
      stroke-linecap: round; stroke-linejoin: round;
    }
    .zen-pending-send[data-phase="scheduling"] .zen-pending-ring,
    .zen-pending-send[data-phase="scheduling"] .zen-pending-count,
    .zen-pending-send[data-phase="dispatching"] .zen-pending-ring,
    .zen-pending-send[data-phase="dispatching"] .zen-pending-count,
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-ring,
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-count { display: none; }
    .zen-pending-send[data-phase="scheduling"] .zen-pending-plane,
    .zen-pending-send[data-phase="dispatching"] .zen-pending-plane { display: block; }
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-check { display: block; }
    .zen-pending-send[data-phase="dispatching"] .zen-pending-plane {
      animation: zen-send-plane 160ms cubic-bezier(.16,1,.3,1) both;
    }
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-check {
      animation: zen-send-check 170ms cubic-bezier(.16,1,.3,1) both;
    }
    .zen-pending-undo {
      margin: 0 0 0 2px; padding: 3px 1px; border: 0;
      color: var(--zen-label-color); background: transparent;
      font: inherit; font-weight: 700; line-height: 1; cursor: pointer;
    }
    .zen-pending-undo:hover, .zen-pending-undo:focus-visible {
      text-decoration: underline; outline: none;
    }
    .zen-msg-pending.zen-msg-arrival {
      transform-origin: top right;
      animation: zen-msg-arrival 200ms cubic-bezier(.16,1,.3,1) both;
    }
    .zen-msg-pending.zen-msg-arrival > .zen-msg-header::after {
      content: ""; position: absolute; inset: 3px 0;
      border-radius: 10px; pointer-events: none;
      background: rgba(127,127,127,0.09);
      animation: zen-msg-wash 420ms ease-out both;
    }
    @keyframes zen-msg-arrival {
      from { opacity: .2; transform: translateY(10px) scale(.992); }
      to { opacity: 1; transform: translateY(0) scale(1); }
    }
    @keyframes zen-msg-wash {
      from { opacity: 1; }
      to { opacity: 0; }
    }
    @keyframes zen-send-plane {
      from { opacity: .45; transform: translate(-3px, 2px) scale(.86); }
      to { opacity: 1; transform: translate(0, 0) scale(1); }
    }
    @keyframes zen-send-check {
      from { opacity: .35; transform: scale(.72); }
      to { opacity: 1; transform: scale(1); }
    }
    @media (prefers-reduced-motion: reduce) {
      .zen-msg-pending.zen-msg-arrival {
        transform: none;
        animation: zen-msg-reduced-arrival 100ms ease-out both;
      }
      .zen-msg-pending.zen-msg-arrival > .zen-msg-header::after {
        animation: zen-msg-wash 100ms ease-out both;
      }
      .zen-pending-send[data-phase="dispatching"] .zen-pending-plane,
      .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-check {
        animation: none;
      }
    }
    @keyframes zen-msg-reduced-arrival {
      from { opacity: .65; }
      to { opacity: 1; }
    }
    .zen-message-action {
      width: 28px; height: 28px; margin: 0; padding: 0; border: 0;
      display: inline-flex; align-items: center; justify-content: center;
      border-radius: 6px; font: inherit; font-size: 20px; line-height: 1;
      color: var(--zen-secondary-label-color); background: transparent; cursor: pointer;
    }
    .zen-message-action:hover, .zen-message-action:focus-visible {
      color: var(--zen-label-color); background: rgba(127,127,127,0.12); outline: none;
    }
    .zen-message-action svg {
      width: 18px; height: 18px; fill: none; stroke: currentColor;
      stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round;
    }
    .zen-message-menu-wrap { position: relative; display: inline-flex; }
    .zen-message-menu {
      position: absolute; z-index: 20; top: 26px; right: 0;
      min-width: 124px; box-sizing: border-box; padding: 5px;
      border: 1px solid var(--zen-separator-color); border-radius: 9px;
      background: var(--zen-email-bg);
      box-shadow: 0 8px 24px rgba(0,0,0,0.18);
    }
    .zen-message-menu button {
      width: 100%; padding: 7px 9px; border: 0; border-radius: 6px;
      display: block; box-sizing: border-box; text-align: left;
      color: var(--zen-label-color); background: transparent; font: inherit; font-size: 12px;
      cursor: pointer;
    }
    .zen-message-menu button:hover, .zen-message-menu button:focus-visible {
      background: rgba(127,127,127,0.12); outline: none;
    }
    .zen-envelope-details {
      margin: 0 12px 8px 59px; padding: 12px 16px;
      border: 1px solid var(--zen-separator-color); border-radius: 10px;
      color: var(--zen-label-color); background: rgba(127,127,127,0.06);
      font-size: 12px; line-height: 1.45;
    }
    .zen-envelope-row { display: grid; grid-template-columns: 54px minmax(0, 1fr); gap: 10px; }
    .zen-envelope-row + .zen-envelope-row { margin-top: 4px; }
    .zen-envelope-row dt {
      margin: 0; color: var(--zen-secondary-label-color); text-align: right; text-transform: lowercase;
    }
    .zen-envelope-row dd { min-width: 0; margin: 0; overflow-wrap: anywhere; }
    .zen-msg-attachments {
      display: flex; flex-wrap: wrap; align-items: center; gap: 6px;
      margin: 10px 12px 16px;
    }
    .zen-attachment-chip {
      max-width: min(320px, 100%);
      display: inline-flex; align-items: stretch;
      box-sizing: border-box; overflow: hidden;
      border: 1px solid var(--zen-separator-color); border-radius: 7px;
      color: var(--zen-label-color); background: rgba(127,127,127,0.055);
    }
    .zen-attachment-chip:hover, .zen-attachment-chip:focus-within {
      background: rgba(127,127,127,0.10);
    }
    .zen-attachment-open, .zen-attachment-save {
      margin: 0; border: 0; color: inherit; background: transparent;
      font: inherit; cursor: pointer;
    }
    .zen-attachment-open {
      min-width: 0; height: 50px; padding: 0 14px;
      display: inline-flex; align-items: center; gap: 6px;
    }
    .zen-file { min-width: 0; display: flex; flex-direction: column; gap: 2px; text-align: left; }
    .zen-file-size { font-size: 11px; color: var(--zen-secondary-label-color); }
    .zen-attachment-name {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      font-size: 12px;
    }
    .zen-attachment-open svg, .zen-attachment-save svg {
      flex: none; width: 15px; height: 15px;
      fill: none; stroke: currentColor; stroke-width: 1.65;
      stroke-linecap: round; stroke-linejoin: round;
      color: var(--zen-secondary-label-color);
    }
    .zen-attachment-save {
      flex: none; width: 36px; padding: 0;
      display: inline-flex; align-items: center; justify-content: center;
      border-left: 1px solid var(--zen-separator-color);
    }
    .zen-attachment-save:hover { background: rgba(127,127,127,0.10); }
    .zen-attachment-open:focus-visible, .zen-attachment-save:focus-visible {
      outline: 2px solid var(--zen-link-color); outline-offset: -2px;
    }
    .zen-inline-reply-slot {
      height: 0; box-sizing: border-box; margin: 0 12px;
      overflow: hidden; pointer-events: none;
    }
    .zen-inline-reply-slot.is-active {
      overflow: visible;
    }
    .zen-inline-reply-slot.has-draft {
      height: 42px !important; overflow: visible; pointer-events: auto;
    }
    .zen-inline-draft {
      display: none; width: 100%; height: 36px; box-sizing: border-box;
      margin: 0; padding: 0 8px; border: 0;
      align-items: center; gap: 5px; overflow: hidden;
      color: var(--zen-label-color); background: transparent;
      font: inherit; font-size: 12px; text-align: left; cursor: pointer;
      border-top: 1px solid var(--zen-separator-color);
    }
    .zen-inline-reply-slot.has-draft .zen-inline-draft { display: flex; }
    .zen-inline-draft:hover, .zen-inline-draft:focus-visible {
      background: rgba(127,127,127,0.08); outline: none;
    }
    .zen-inline-draft-title {
      flex: none; color: var(--zen-draft-color); font-weight: 700;
    }
    .zen-inline-draft-preview {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      color: var(--zen-secondary-label-color);
    }
    details.zen-msg:not([open]) .zen-msg-body { display: none; }
    details.zen-msg:not([open]) .zen-msg-attachments { display: none; }
    details.zen-msg:not([open]) .zen-inline-reply-slot { display: none; }
    details.zen-msg[open] .zen-msg-body,
    .zen-msg-latest .zen-msg-body { display: block; }
    details.zen-msg:not([open]) .zen-recipient-toggle,
    details.zen-msg:not([open]) .zen-envelope-details { display: none; }
    details.zen-msg[open] .zen-snippet,
    .zen-msg-latest .zen-snippet { display: none; }
    .zen-msg-frame {
      display: block;
      width: 100%;
      min-height: 72px;
      border: 0;
      background: transparent;
    }
    :root[data-zenmail-dark-mode="true"] .zen-msg-frame:not([data-zenmail-appearance-ready="true"]) {
      visibility: hidden;
    }
    .zen-msg:has(+ .history-group)::after { display: none; }
    .history-group { min-height: 38px; box-sizing: border-box; }
    .history-group > summary {
      display: flex; align-items: center; min-height: 38px; padding: 0 12px;
      box-sizing: border-box; list-style: none; cursor: pointer;
    }
    .history-group > summary::-webkit-details-marker { display: none; }
    .history-divider {
      flex: 1 1 0; height: 1px; background: var(--zen-separator-color);
    }
    .history-count-btn {
      display: inline-block; line-height: 26px;
      flex: 0 0 auto; margin: 0 12px;
      height: 26px; padding: 0 12px; border-radius: 999px;
      border: 1px solid var(--zen-separator-color);
      background: var(--zen-email-bg);
      color: var(--zen-secondary-label-color);
      font-size: 12px; font-weight: 500;
    }
    .history-disclosure:hover .history-count-btn { background: rgba(127,127,127,0.08); color: var(--zen-label-color); }
    .history-group:not([open]) .collapsed-history { display: none; }
    .history-group[open] .history-show, .history-group:not([open]) .history-hide { display: none; }
    """

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeAttribute(_ text: String) -> String {
        escape(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: - Shared canvas CSS

    /// Canvas rules for color-neutral bodies (used by single and card modes).
    private static let adaptiveCanvasCSS = """
    html, body { margin: 0; background: var(--zen-email-bg); }
    body { color: var(--zen-email-fg); }
    a { color: var(--zen-link-color); }
    blockquote {
      margin: 0.4em 0 0.4em 2px;
      padding-left: 12px;
      border-left: 2px solid var(--zen-separator-color);
      color: var(--zen-secondary-label-color);
    }
    .zen-email-canvas { padding: 8px 22px 20px; }
    """

    /// Canvas rules for author-styled bodies: app chrome stays adaptive, while
    /// the author content keeps a forced-light white card.
    private static let styledCanvasCSS = """
    html, body { margin: 0; background: transparent; }
    body { color: var(--zen-email-fg); }
    .zen-email-author-styled {
      color-scheme: light;
      background: #ffffff;
      color: #1a1a1a;
      border-radius: 10px;
      padding: 18px 22px 26px;
      margin: 0 12px 12px;
    }
    .zen-email-author-styled a { color: #0b66c3; }
    :root[data-zenmail-dark-mode="true"] .zen-email-author-styled {
      color-scheme: dark;
      background: transparent;
      color: var(--zen-email-fg);
      border-radius: 0;
    }
    :root[data-zenmail-dark-mode="true"] .zen-email-author-styled a {
      color: var(--zen-link-color);
    }
    """

    private static func document(
        css: String,
        bodyHTML: String,
        remoteImages: Bool,
        canvasClass: String,
        darkMode: Bool = false,
        pendingDarkAppearance: Bool = false
    ) -> String {
        document(
            css: css,
            rawBody: "<div class=\"\(canvasClass)\">\(bodyHTML)</div>",
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingDarkAppearance: pendingDarkAppearance
        )
    }

    private static func document(
        css: String,
        rawBody: String,
        remoteImages: Bool,
        frameSource: String = "'none'",
        darkMode: Bool = false,
        pendingDarkAppearance: Bool = false
    ) -> String {
        var attributes: [String] = []
        if pendingDarkAppearance {
            attributes.append(#"class="zen-mail-forced-light""#)
        }
        if darkMode {
            attributes.append(#"data-zenmail-requested-dark-mode="true""#)
            if pendingDarkAppearance {
                attributes.append(#"data-zenmail-appearance="pending""#)
            } else {
                attributes.append(#"data-zenmail-dark-mode="true""#)
            }
        }
        let htmlAttributes = attributes.isEmpty ? "" : " " + attributes.joined(separator: " ")
        return """
        <!doctype html>
        <html\(htmlAttributes)>
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: cid: \(renderingScheme):\(remoteImages ? " http: https:" : ""); media-src data: cid:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-src \(frameSource); object-src 'none';">
            <style data-zenmail-owned-style="true">
              :root {
                color-scheme: light dark;
                --zen-label-color: var(--NSColor_labelColor, CanvasText);
                --zen-text-color: var(--NSColor_textColor, CanvasText);
                --zen-secondary-label-color: var(--NSColor_secondaryLabelColor, GrayText);
                --zen-link-color: var(--NSColor_linkColor, LinkText);
                --zen-separator-color: var(--NSColor_separatorColor, rgba(127,127,127,0.28));
                --zen-draft-color: #2f8f4e;
                --zen-email-bg: Canvas;
                --zen-email-fg: var(--zen-text-color);
                --zen-email-force-light-fg: #1a1a1a;
                --zen-email-dark-border: #3d4046;
              }
              :root:not([data-zenmail-dark-mode="true"]) {
                --zen-secondary-label-color: #626267;
              }
              :root[data-zenmail-dark-mode="true"] {
                color-scheme: dark;
                --zen-secondary-label-color: rgba(240,240,242,0.72);
                --zen-link-color: #7ab6ff;
                --zen-separator-color: rgba(255,255,255,0.14);
                --zen-draft-color: #68d391;
                --zen-email-bg: \(MailFrameFormatter.darkCanvasCSSColor);
                --zen-email-fg: #f0f0f2;
              }
              :root.zen-mail-forced-light {
                color-scheme: light;
                background: #ffffff;
                color: var(--zen-email-force-light-fg);
                --zen-email-bg: #ffffff;
                --zen-email-fg: var(--zen-email-force-light-fg);
                --zen-link-color: #0b66c3;
              }
              :root[data-zenmail-appearance="pending"] {
                background: \(MailFrameFormatter.darkCanvasCSSColor);
                --zen-email-bg: \(MailFrameFormatter.darkCanvasCSSColor);
              }
              :root[data-zenmail-appearance="pending"] .zen-email-canvas {
                visibility: hidden;
              }
              body {
                box-sizing: border-box;
                background: var(--zen-email-bg);
                color: var(--zen-email-fg);
                font: 15px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif;
                -webkit-text-size-adjust: 100%;
                word-break: break-word;
                overflow-x: hidden;
              }
              img, video { max-width: 100%; height: auto; }
              img:not([src]), img[src=""] { display: none !important; }
              table { max-width: 100%; }
              pre { white-space: pre-wrap; word-break: break-word; }
              code { word-break: break-word; }
              hr.zen-msg-sep {
                border: none;
                border-top: 1px solid var(--zen-separator-color);
                margin: 26px 0;
              }
            </style>
            <style data-zenmail-dynamic-style="true">\(css)</style>
          </head>
          <body>
            \(rawBody)
          </body>
        </html>
        """
    }

    private static func inlineResourcesFingerprint(
        _ inlineImageResources: [String: [String: EmailInlineImageResource]]
    ) -> String {
        inlineImageResources.keys.sorted().map { messageID in
            let images = inlineImageResources[messageID] ?? [:]
            let entries = images.keys.sorted().compactMap { contentID -> String? in
                guard let resource = images[contentID] else { return nil }
                return [
                    contentID, resource.accountID, resource.messageID,
                    resource.attachmentID, resource.mimeType, String(resource.sizeBytes),
                ].joined(separator: "=")
            }
            return messageID + "|" + entries.joined(separator: ",")
        }.joined(separator: ";")
    }

    private static func attachmentFingerprint(
        _ attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]]
    ) -> String {
        attachmentsByMessageID.keys.sorted().map { messageID in
            let attachments = attachmentsByMessageID[messageID, default: []]
                .filter { !$0.inline }
                .sorted {
                    if $0.id == $1.id { return $0.filename < $1.filename }
                    return $0.id < $1.id
                }
                .map {
                    [
                        $0.id, $0.filename, $0.mimeType, String($0.sizeBytes),
                    ].joined(separator: "=")
                }
            return messageID + "|" + attachments.joined(separator: ",")
        }.joined(separator: ";")
    }

    private static func normalizedResources(
        _ resources: [String: EmailInlineImageResource]
    ) -> [String: EmailInlineImageResource] {
        var normalized: [String: EmailInlineImageResource] = [:]
        for contentID in resources.keys.sorted() {
            guard let key = MailContentID.normalizedIdentifier(contentID),
                  normalized[key] == nil,
                  let resource = resources[contentID]
            else { continue }
            normalized[key] = resource
        }
        return normalized
    }

    private static func messageFingerprint(_ messages: [MailMessage]) -> String {
        messages.map { message in
            let recipients = message.recipients.map { recipient in
                [recipient.name ?? "", recipient.email, recipient.kind].joined(separator: "\u{1f}")
            }.joined(separator: "\u{1e}")
            return [
                message.id,
                message.threadID,
                message.senderName ?? "",
                message.senderEmail ?? "",
                message.subject,
                String(message.timestamp),
                message.bodyHTML,
                message.bodyText ?? "",
                recipients,
            ].joined(separator: "\u{1d}")
        }.joined(separator: "\u{1c}")
    }

    private static func stringMapFingerprint(_ values: [String: String]) -> String {
        values.keys.sorted().map { key in
            "\(key)\u{1f}\(values[key] ?? "")"
        }.joined(separator: "\u{1e}")
    }

    private static func renderedEntryPath(seed: String) -> String {
        let digest = SHA256.hash(data: Data(seed.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func threadDocumentPath(entryPath: String) -> String {
        "/thread/\(entryPath)"
    }

    private static func frameDocumentPath(entryPath: String, frameID: String) -> String {
        "/message/\(entryPath)/\(frameID)"
    }

    private static func inlineImageResourcePath(
        entryPath: String,
        frameID: String,
        resourceID: String
    ) -> String {
        "/resource/\(entryPath)/\(frameID)/\(resourceID)"
    }

    private static func renderURL(path: String) -> URL {
        var components = URLComponents()
        components.scheme = renderingScheme
        components.host = "email"
        components.path = path
        return components.url!
    }
}
