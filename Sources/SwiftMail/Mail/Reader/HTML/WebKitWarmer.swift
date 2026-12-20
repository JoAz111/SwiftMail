// SPDX-License-Identifier: MIT

// Owns reusable WebKit instances, app-scheme document serving, tracker-rule installation,
// and document-height invalidation for email bodies. HTML construction and sanitization
// remain in the mail-rendering pipeline; SwiftUI only mounts the prepared web views.

import AppKit
import WebKit

typealias EmailInlineImageResourceLoader = @Sendable (EmailInlineImageResource) async throws -> Data

/// Keeps WebKit warm so email bodies paint instantly. `WKWebView` runs its content
/// in a separate process that takes time to spawn the first time; this holds one
/// reusable, pre-warmed web view per simultaneously mountable surface and spins that
/// process up before use, so opening mail reuses warm views instead of instantiating
/// new ones for each presentation.
@MainActor
final class WebKitWarmer {
    static let shared = WebKitWarmer()
    static let heightInvalidationMessageName = "swiftMailHeightInvalidated"
    static let messageActionMessageName = "swiftMailMessageAction"
    static let messageActionContentWorld = WKContentWorld.world(name: "app.swiftmail.message-actions")
    static let externalLinkMessageName = "swiftMailExternalLink"
    static let externalLinkContentWorld = WKContentWorld.world(name: "app.swiftmail.external-links")
    /// Which UI surface a body renders on. Each surface gets its own reusable
    /// web view so simultaneous presentations cannot steal or reparent one
    /// another.
    enum Surface: Hashable, CaseIterable {
        case reading
        case zen
        case replyQuote

        var collapsesThreadHistoryOnMount: Bool {
            switch self {
            case .reading, .zen:
                true
            case .replyQuote:
                false
            }
        }

        var remeasuresCommittedDocumentOnDedupe: Bool {
            switch self {
            case .reading, .zen:
                false
            case .replyQuote:
                true
            }
        }
    }

    struct MessageAction: Equatable, Sendable {
        enum Kind: String, Equatable, Sendable {
            case reply
            case replyAll = "reply-all"
            case forward
            case undoSend = "undo-send"
            case resumeDraft = "resume-draft"
            case openAttachment = "open-attachment"
            case saveAttachment = "save-attachment"
        }

        let kind: Kind
        let messageID: MailMessage.ID
        let attachmentID: MessageAttachment.ID?

        init(
            kind: Kind,
            messageID: MailMessage.ID,
            attachmentID: MessageAttachment.ID? = nil
        ) {
            self.kind = kind
            self.messageID = messageID
            self.attachmentID = attachmentID
        }
    }

    struct InlineReplyDraftMarker: Equatable, Sendable {
        let messageID: MailMessage.ID
        let title: String
        let preview: String
    }

    struct InlineReplyPresentation: Equatable, Sendable {
        static let empty = InlineReplyPresentation(
            activeMessageID: nil,
            activeHeight: 0,
            draftMarkers: []
        )

        let activeMessageID: MailMessage.ID?
        let activeHeight: CGFloat
        let draftMarkers: [InlineReplyDraftMarker]
    }

    struct InlineReplyAnchor: Equatable, Sendable {
        let messageID: MailMessage.ID
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    enum NavigationFailureDisposition: Equatable {
        case ignored
        case retrying
        case terminalPlaceholder
    }

    /// Reused for every reading-pane email body — created once, on first use
    /// (`prewarm()` or the first presentation), never re-instantiated.
    /// `shared` is first touched from `App.init` to register the inline-image
    /// loader, so construction must not build a `WKWebView` before a window.
    var readingWebView: ScrollForwardingWebView?
    var emailWebView: ScrollForwardingWebView {
        if let readingWebView { return readingWebView }
        let webView = makeSurfaceWebView(for: .reading)
        readingWebView = webView
        return webView
    }
    /// Zen Mode's own instance, created lazily on first Zen entry.
    var zenWebView: ScrollForwardingWebView?
    /// Expanded inline replies own a third instance so they can remain visible
    /// beside the reading document without reparenting either surface.
    var replyQuoteWebView: ScrollForwardingWebView?

    let heightInvalidationHandler = HeightInvalidationHandler()
    let messageActionHandler = MessageActionHandler()
    let schemeHandler = EmailDocumentSchemeHandler()
    let trackerRulesLoader: () async -> WKContentRuleList?
    let externalURLOpener: (URL) -> Void
    typealias IdleScheduler = (@escaping @MainActor () -> Void) -> Void
    struct HeightInvalidationCallback {
        let owner: UUID
        let presented: (String) -> Void
        let callback: (_ location: String, _ height: CGFloat) -> Void
    }
    var readableLocation: [Surface: String] = [:]
    struct MessageActionCallback {
        let owner: UUID
        let callback: (MessageAction) -> Void
    }
    struct InlineReplyAnchorCallback {
        let owner: UUID
        let callback: (_ location: String, _ anchor: InlineReplyAnchor?) -> Void
    }

    var heightInvalidationCallbacks: [Surface: HeightInvalidationCallback] = [:]
    var messageActionCallbacks: [Surface: MessageActionCallback] = [:]
    var inlineReplyAnchorCallbacks: [Surface: InlineReplyAnchorCallback] = [:]
    var inlineReplyPresentations: [Surface: InlineReplyPresentation] = [:]
    var messageAvatars: [Surface: [String: String]] = [:]
    var requestedDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    var submittedDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    var committedDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    var pendingDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    var activeNavigation: [Surface: WKNavigation] = [:]
    var activeHostPatchTokens: [Surface: UUID] = [:]
    var presentationReconciliationTokens: [Surface: UUID] = [:]
    var terminalFailureNavigation: [Surface: WKNavigation] = [:]
    var recoveryAttempts: [Surface: Int] = [:]
    var prewarmedHTML: [Surface: String] = [:]
    var revealGates: [Surface: EmailPresentationRevealGate] = [:]
    var trackerRulesTask: Task<WKContentRuleList?, Never>?
    var trackerRules: WKContentRuleList?
    var trackerRulesResolved = false
    var trackerRulesInstalledWebViews: Set<ObjectIdentifier> = []
    var warmed = false
#if DEBUG
    var debugLoadSubmissionCounts: [Surface: UInt64] = [:]
#endif

    init(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        externalURLOpener: @escaping (URL) -> Void
    ) {
        self.trackerRulesLoader = trackerRulesLoader
        self.externalURLOpener = externalURLOpener
        heightInvalidationHandler.warmer = self
        messageActionHandler.warmer = self
    }

    convenience init(trackerRulesLoader: @escaping () async -> WKContentRuleList?) {
        self.init(
            trackerRulesLoader: trackerRulesLoader,
            externalURLOpener: Self.openExternalURL
        )
    }

    private convenience init() {
        self.init(trackerRulesLoader: Self.loadTrackerRules)
    }

    /// One ephemeral store for every mail surface. `nonPersistent()` returns
    /// a *new* store per call, so per-view stores gave the reading, Zen, and
    /// reply-quote views separate in-memory caches and network sessions for
    /// the same remote images. Nothing is written to disk either way.
    @MainActor static let sharedWebsiteDataStore = WKWebsiteDataStore.nonPersistent()
}
