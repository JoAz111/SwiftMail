// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension WebKitWarmer {
    func installTrackerRulesIfNeeded(on webView: ScrollForwardingWebView) {
        guard let trackerRules else { return }
        let identifier = ObjectIdentifier(webView)
        guard trackerRulesInstalledWebViews.insert(identifier).inserted else { return }
        webView.configuration.userContentController.add(trackerRules)
    }

    func applyMessageAvatars(to webView: WKWebView, surface: Surface) {
        let avatars = messageAvatars[surface] ?? [:]
        webView.callAsyncJavaScript(
            """
            var values = avatars || {};
            document.querySelectorAll('.zen-msg[data-sender-email]').forEach(function (message) {
              var avatar = message.querySelector('.zen-avatar');
              if (!avatar) return;
              var email = (message.dataset.senderEmail || '').toLowerCase();
              var uri = values[email];
              avatar.replaceChildren();
              if (uri) {
                avatar.classList.add('has-img');
                avatar.removeAttribute('style');
                var image = document.createElement('img');
                image.className = 'zen-avatar-img';
                image.alt = '';
                image.src = uri;
                avatar.appendChild(image);
              } else {
                avatar.classList.remove('has-img');
                avatar.style.background = avatar.dataset.fallbackColor || '#777';
                avatar.style.color = '#fff';
                avatar.textContent = avatar.dataset.initial || '';
              }
            });
            """,
            arguments: ["avatars": avatars],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    func applyInlineReplyPresentation(for surface: Surface) {
        let presentation = inlineReplyPresentations[surface] ?? .empty
        let webView = webView(for: surface)
        guard let document = committedDocument[surface],
              webView.url == document.entryURL,
              !webView.isLoading
        else {
            return
        }

        let activeMessageID = presentation.activeMessageID.flatMap {
            document.messageIDs.contains($0) ? $0 : nil
        }
        let markers = presentation.draftMarkers
            .filter { document.messageIDs.contains($0.messageID) }
            .map {
                [
                    "messageID": $0.messageID,
                    "title": $0.title,
                    "preview": $0.preview,
                ]
            }
        webView.callAsyncJavaScript(
            Self.inlineReplyLayoutScript,
            arguments: [
                "activeMessageID": activeMessageID ?? "",
                "activeHeight": max(0, presentation.activeHeight),
                "draftMarkers": markers,
            ],
            in: nil,
            in: .defaultClient,
            completionHandler: nil
        )
    }

    static func loadTrackerRules() async -> WKContentRuleList? {
        try? await MailRenderingResources.loadTrackerRules()
    }

    static func openExternalURL(_ url: URL) {
        NSWorkspace.shared.open(url, configuration: .init()) { _, error in
            if let error {
                ZenLog.render.error(
                    "external mail link failed to open: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

#if DEBUG
    func debugPendingEmailHTML(for surface: Surface) -> String? {
        pendingDocument[surface]?.parentHTML
    }

    func debugLoadedEmailHTML(for surface: Surface) -> String? {
        submittedDocument[surface]?.parentHTML ?? prewarmedHTML[surface]
    }

    func debugRequestedEmailHTML(for surface: Surface) -> String? {
        requestedDocument[surface]?.parentHTML
    }

    func debugCommittedEmailHTML(for surface: Surface) -> String? {
        committedDocument[surface]?.parentHTML
    }

    func debugActiveNavigation(for surface: Surface) -> WKNavigation? {
        activeNavigation[surface]
    }

    func debugTerminalFailureNavigation(for surface: Surface) -> WKNavigation? {
        terminalFailureNavigation[surface]
    }

    func debugRecoveryAttemptCount(for surface: Surface) -> Int {
        recoveryAttempts[surface, default: 0]
    }

    func debugLoadSubmissionCount(for surface: Surface) -> UInt64 {
        debugLoadSubmissionCounts[surface, default: 0]
    }

    func debugRegisteredDocumentPaths(for surface: Surface) -> Set<String> {
        schemeHandler.registeredPaths(for: surface)
    }

    func debugAvailableDocumentPaths() -> Set<String> {
        schemeHandler.availablePaths()
    }

    func debugRegisteredInlineImagePaths(for surface: Surface) -> Set<String> {
        schemeHandler.registeredInlineImagePaths(for: surface)
    }

    func debugInlineImageLoadCount() -> UInt64 {
        schemeHandler.inlineImageLoadCount()
    }

    /// Reports whether a surface's `WKWebView` exists without creating it.
    func debugHasWebView(for surface: Surface) -> Bool {
        switch surface {
        case .reading: readingWebView != nil
        case .zen: zenWebView != nil
        case .replyQuote: replyQuoteWebView != nil
        }
    }

    func debugLastReveal(for surface: Surface) -> EmailPresentationRevealGate.Reveal? {
        revealGates[surface]?.lastReveal
    }

    func debugTrackerRulesInstalled(for surface: Surface) -> Bool {
        trackerRulesInstalledWebViews.contains(ObjectIdentifier(webView(for: surface)))
    }
#endif

    func publishHeight(
        from webView: WKWebView?,
        location: String,
        height: CGFloat,
        inlineReplyAnchor: InlineReplyAnchor?,
        latestFrameReady: Bool = false
    ) {
        let surface: Surface?
        if webView === readingWebView {
            surface = .reading
        } else if webView === zenWebView {
            surface = .zen
        } else if webView === replyQuoteWebView {
            surface = .replyQuote
        } else {
            surface = nil
        }
        guard let surface, let webView else { return }
        if latestFrameReady,
           case .reveal(let reveal) = revealGates[surface, default: EmailPresentationRevealGate()]
            .latestFrameReady(location: location, height: height) {
            // Height rides in the same message: the reveal and the resize land
            // in this main-actor turn (the callback below delivers the height).
            apply(
                .reveal(.init(location: reveal.location, trigger: reveal.trigger, height: nil)),
                in: webView,
                surface: surface
            )
        }
        // A slow frame may arrive after the cosmetic reveal timeout.
        if latestFrameReady, revealGates[surface]?.lastReveal?.location == location {
            recordReadable(location, surface: surface)
        }
        heightInvalidationCallbacks[surface]?.callback(location, height)
        inlineReplyAnchorCallbacks[surface]?.callback(location, inlineReplyAnchor)
    }

    func publishMessageAction(
        from webView: WKWebView?,
        kind: MessageAction.Kind,
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID? = nil
    ) {
        let surface: Surface?
        if webView === readingWebView {
            surface = .reading
        } else if webView === zenWebView {
            surface = .zen
        } else if webView === replyQuoteWebView {
            surface = .replyQuote
        } else {
            surface = nil
        }
        guard let surface,
              let document = committedDocument[surface],
              webView?.url == document.entryURL,
              document.messageIDs.contains(messageID)
        else { return }
        switch kind {
        case .openAttachment, .saveAttachment:
            guard let attachmentID,
                  document.attachmentIDsByMessageID[messageID]?.contains(attachmentID) == true
            else { return }
        default:
            break
        }
        messageActionCallbacks[surface]?.callback(
            MessageAction(
                kind: kind,
                messageID: messageID,
                attachmentID: attachmentID
            )
        )
    }
}
