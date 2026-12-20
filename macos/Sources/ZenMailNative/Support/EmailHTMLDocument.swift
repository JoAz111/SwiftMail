// SPDX-License-Identifier: MIT

// Builds the app-owned HTML documents that WebKit displays for single messages and
// threads. Message bodies must already be sanitized by the mail engine; this layer adds
// CSP isolation, rendering policy, dark-mode treatment, card chrome, and scheme URLs.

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

    static func adaptive(_ bodyHTML: String, remoteImages: Bool, darkMode: Bool) -> String {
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
            messages: messages, fallbackHTML: fallbackHTML, messageAvatars: messageAvatars,
            inlineImageResources: inlineImageResources, attachmentsByMessageID: attachmentsByMessageID,
            remoteImages: remoteImages, darkMode: darkMode,
            pendingSendStates: pendingSendStates, currentUserEmail: currentUserEmail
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
            let input = frameInput(
                for: message, index: index, entryPath: entryPath, remoteImages: remoteImages,
                darkMode: darkMode, inline: inlineImageResources[message.id] ?? [:],
                registeredResources: &registeredResources
            )
            if index == messages.count - 1 {
                frameDocuments[framePath] = String(decoding: input.renderedData(), as: UTF8.self)
            } else {
                deferredFrameDocuments[framePath] = input
            }
            let isLatest = index == messages.count - 1
            return card(
                message, isLatest: isLatest, avatarURI: avatar,
                bodyMarkup: frameMarkup(url: renderURL(path: framePath), loadEagerly: isLatest),
                attachments: attachmentsByMessageID[message.id, default: []].filter { !$0.inline },
                pendingSendState: pendingSendStatesByMessageID[message.id],
                currentUserEmail: currentUserEmail
            )
        }
        let body = assembleWithHistoryGroup(cards)
        let css = isColorNeutral(joined) ? adaptiveCanvasCSS + cardChromeCSS : styledCanvasCSS + cardChromeCSS
        return RenderedDocument(
            parentHTML: document(
                css: css, rawBody: body, remoteImages: remoteImages, frameSource: "\(renderingScheme):",
                darkMode: darkMode
            ),
            frameDocuments: frameDocuments,
            deferredFrameDocuments: deferredFrameDocuments,
            inlineImageResources: registeredResources,
            entryPath: entryPath,
            threadID: messages.first?.threadID,
            messageIDs: Set(messages.map(\.id)),
            attachmentIDsByMessageID: attachmentIDs(messages, attachmentsByMessageID),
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

    private static func frameInput(
        for message: MailMessage, index: Int, entryPath: String, remoteImages: Bool, darkMode: Bool,
        inline: [String: EmailInlineImageResource], registeredResources: inout [String: EmailInlineImageResource]
    ) -> FrameDocumentInput {
        let resources = normalizedResources(inline)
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
        return FrameDocumentInput(
            bodyHTML: message.bodyHTML, cidURLs: resourceURLs, remoteImages: remoteImages,
            darkMode: darkMode
        )
    }

    private static func attachmentIDs(
        _ messages: [MailMessage], _ attachments: [MailMessage.ID: [MessageAttachment]]
    ) -> [MailMessage.ID: Set<MessageAttachment.ID>] {
        Dictionary(uniqueKeysWithValues: messages.map { message in
            let files = attachments[message.id, default: []].lazy.filter { !$0.inline }
            return (message.id, Set(files.map(\.id)))
        })
    }
}
