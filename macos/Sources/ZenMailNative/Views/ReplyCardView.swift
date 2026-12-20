// SPDX-License-Identifier: MIT

import SwiftUI
import InfomaniakRichHTMLEditor
import AppKit

/// Inline reply card mirroring the full-screen compose surface — recipients,
/// body editor, formatting toolbar, and Send button — so replying feels like a
/// compact compose. Hidden and non-interactive until Reply/Reply All opens it.
struct ReplyCardView: View {
    @Bindable var store: MailStore
    @Bindable var settings: SettingsStore
    let darkMode: Bool
    let placementReady: Bool

    @State var to = ""
    @State var cc = ""
    @State var bcc = ""
    @State var bodyHTML = ""
    @State var showRecipients = false
    @State var showCcBcc = false
    @State var showLinkField = false
    @State var showQuotedMessage = false
    @State var renderedReplyQuote: EmailHTMLDocument.RenderedDocument?
    @State var renderedReplyQuoteInput: ReplyQuoteRenderInput?
    @State var linkURL = ""
    @State var sendError: String?
    @State var isSending = false
    @State var bodyEditor: RichHTMLEditorView?
    @State var activeDraftKey: String?
    @State var activeDraftIdentity: DraftEditorLifecycleIdentity?
    @State var resumableReplyIdentities: [DraftEditorSlot: DraftEditorLifecycleIdentity] = [:]
    @State var replyRestoresPersistedDraft = false
    @State var seededBodyHTML = ""
    @State var seededDraftRequest: DraftSaveRequest?
    @State var activeDraftMode = DraftMode.reply
    @State var activeThreadID: String?
    @State var activeReplyToRFCMessageID: String?
    @State var activeSubject = ""
    @State var activeAccountID: String?
    @State var attachments: [OutgoingAttachment] = []
    @State var attachmentGeneration = UUID()
    @State var selectedFromIdentity: SendAsIdentity?
    @State var appliedRecipientSeed: ReplyRecipientSeed?
    @State var recipientEnvelopeConflict = false
    @State var injectedSignatureFooter: String?
    @State var draftRevisionState = DraftEditorRevisionState()
    @State var draftSession: DraftAutosaveSession?
    @State var draftSessionTask: Task<DraftAutosaveSession?, Never>?
    @State var draftTeardownTask: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    @State var draftStatusTask: Task<Void, Never>?
    @State var draftNotSaved = false
    @State var draftLocalOnly = false
    @StateObject var attributes = TextAttributes()
    @State var editorFocus = ComposeEditorFocusCoordinator()
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var isVisible: Bool { store.isReplyCardVisible }

    static let focusEditorScript = """
    (() => {
      const editor = document.getElementById("swift-rich-html-editor");
      if (!editor) return false;
      editor.focus();
      const target = editor.firstChild || editor;
      const range = document.createRange();
      range.setStart(target, 0);
      range.collapse(true);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      window.scrollTo(0, 0);
      editor.scrollTop = 0;
      return document.activeElement === editor || editor.contains(document.activeElement);
    })()
    """

    var body: some View {
        VStack(spacing: 0) {
            header

            if authenticatedFromIdentities.count > 1 {
                FromIdentityPicker(
                    identities: authenticatedFromIdentities,
                    fallbackEmail: store.activeAccountEmail,
                    selection: selectedFromIdentity,
                    onSelect: selectFromIdentity
                )
                .padding(.horizontal, 18)
            }

            if recipientsVisible {
                recipients
            }

            if recipientsVisible {
                Rectangle()
                    .fill(ZenPalette.border)
                    .frame(height: 1)
                    .padding(.horizontal, 18)
            }

            ComposeBodyEditor(
                html: $bodyHTML,
                attributes: attributes,
                minHeight: replyEditorMinimumHeight,
                onEditorReady: { editor in
                    bodyEditor = editor
                    editorFocus.attach(editor)
                },
                onEditorLoaded: { editor in
                    editorFocus.editorDidLoad(editor)
                }
            )
                .allowsHitTesting(!isSending)
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 4)
                .frame(minHeight: replyEditorMinimumHeight, maxHeight: 320)
                .dropDestination(for: URL.self, isEnabled: !isSending) { urls, _ in
                    guard !urls.isEmpty else { return }
                    ingest(urls)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(attachmentDropDescriptor.label))
                .accessibilityHint(Text(attachmentDropDescriptor.hint))
                .accessibilityValue(Text(attachmentDropDescriptor.value))
                .accessibilityIdentifier(attachmentDropDescriptor.identifier)
                .help(attachmentDropDescriptor.help)

            quotedMessageDisclosure

            if !attachments.isEmpty {
                OutgoingAttachmentChips(
                    attachments: attachments,
                    surface: .reply,
                    onRemove: removeAttachment,
                    removalDisabled: isSending
                )
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            if showLinkField {
                ComposeLinkField(linkURL: $linkURL, onApply: applyLink)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            footer
        }
        .frame(maxWidth: .infinity)
        .background(ZenPalette.bgPrimary, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(ZenPalette.border) }
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .disabled(isSending)
        .accessibilityIdentifier("reply.card")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isVisible)
        // R opens the thread and reply card in one state transaction during
        // the tutorial. In that path this view is first mounted already
        // visible, so the initial callback must seed recipients/draft identity;
        // otherwise Send's ownership guard has no context and silently exits.
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible {
                prefill()
            } else {
                editorFocus.cancel()
                showQuotedMessage = false
                _ = closeReplyDraftSession()
            }
        }
        // Reply → Reply All (or vice-versa) swaps recipients while the card is
        // already open; re-seed To/Cc so Reply All picks up the extra people.
        .onChange(of: replyContextIdentity) { _, _ in
            if isVisible {
                transitionReplyMode()
            }
        }
        .onChange(of: placementReady) { _, ready in
            if ready, isVisible {
                focusBodyEditor()
            }
        }
        .onChange(of: replyRecipientSeed) { _, refreshedSeed in
            guard isVisible, let refreshedSeed else { return }
            refreshAutomaticRecipients(with: refreshedSeed)
        }
        .onChange(of: replyDraftRequest) { _, request in
            guard let request else { return }
            stageReplyUserMutation(request)
        }
        .task(id: replyQuoteRenderInput) {
            await renderReplyQuoteDocument()
        }
    }

    private var replyEditorMinimumHeight: CGFloat {
        150
    }
}
