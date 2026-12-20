// SPDX-License-Identifier: MIT

// Implements full-window compose, search, and Zen Mode presentations plus their shared
// scrim/action controls. Stores own mail data and backend operations; this file coordinates
// overlay-local editor, focus, validation, draft, search-query, and animation state.

import SwiftUI
import InfomaniakRichHTMLEditor
import AppKit

struct OverlayScrim<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LayoutMetrics.cardRadius, style: .continuous)
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea().onTapGesture(perform: onClose)
            content
                .background(AppPalette.bgPrimary)
                .clipShape(shape)
                .overlay { shape.strokeBorder(AppPalette.border).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.24), radius: 24, y: 10)
                .mailPanelEntrance()
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
    }
}

struct ComposeView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    @Bindable var settings: SettingsStore

    @State private var composeExpanded = false
    @State var to = ""
    @State var cc = ""
    @State var bcc = ""
    @State var subject = ""
    @State var bodyHTML = ""
    @State var showCcBcc = false
    @StateObject var attributes = TextAttributes()
    @State var showLinkField = false
    @State var linkURL = ""
    @State var sendError: String?
    @State var isSending = false
    @State var seededBodyHTML = ""
    @State var composeBodyProvenance: ComposeDraftBodyProvenance = .machineSeed
    @State var attachments: [OutgoingAttachment] = []
    @State var composeAccountID: String?
    @State var composeDraftID = "compose:new"
    @State var activeComposeIdentity: DraftEditorLifecycleIdentity?
    @State var resumableComposeIdentity: DraftEditorLifecycleIdentity?
    @State var composeRestoresPersistedDraft = false
    @State var composeLoadsPreparedForward = false
    @State var composeGeneration = UUID()
    @State var removedAttachmentIDs: Set<OutgoingAttachment.ID> = []
    @State var preparationLoadTask: Task<Void, Never>?
    @State var attachmentPreparationFailed = false
    @State var forwardBody: ComposeForwardBodyState?
    @State var selectedFromIdentity: SendAsIdentity?
    @State var injectedSignatureFooter: String?
    @State var showEmptySubjectConfirmation = false
    @State var draftRevisionState = DraftEditorRevisionState()
    @State var draftSession: DraftAutosaveSession?
    @State var draftSessionTask: Task<DraftAutosaveSession?, Never>?
    @State var draftTeardownTask: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    @State var draftStatusTask: Task<Void, Never>?
    @State var draftNotSaved = false
    @State var draftLocalOnly = false

    // Recipient autocomplete: which field is focused, and the suggestions for
    // the fragment being typed in it.
    enum RecipientField: Hashable { case to, cc, bcc }
    @FocusState var focusedRecipientField: RecipientField?
    @FocusState var subjectFocused: Bool
    @State var suggestions: [Contact] = []
    @State var selectedSuggestionIndex = 0
    @State var bodyEditor: RichHTMLEditorView?
    @State var editorFocus = ComposeEditorFocusCoordinator()

    static func requiresEmptySubjectConfirmation(_ subject: String) -> Bool {
        subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var authenticatedFromIdentities: [SendAsIdentity] {
        SendAsIdentitySelection.authenticatedIdentities(
            gmailIdentities: settings.identities,
            accountEmail: store.activeAccountEmail
        )
    }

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
        GeometryReader { geometry in
            let maxWidth = min(960, geometry.size.width - 48)
            let maxHeight = min(900, geometry.size.height - 76)
            let width = composeExpanded ? maxWidth : min(760, maxWidth)
            let height = composeExpanded ? maxHeight : min(644, maxHeight)
            ZStack {
                Color.black.opacity(0.30)
                    .contentShape(Rectangle())
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("New message").font(.system(size: 17, weight: .semibold))
                        Spacer(minLength: 6)
                        if maxWidth > 760 || maxHeight > 644 {
                            Button { composeExpanded.toggle() } label: {
                                Image(systemName: composeExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                    .frame(width: 27, height: 27)
                            }
                            .help(composeExpanded ? "Restore size" : "Expand editor")
                            .accessibilityLabel(composeExpanded ? "Restore size" : "Expand editor")
                        }
                        Button(action: closeForAccessibilityEscape) {
                            Image(systemName: "xmark").frame(width: 27, height: 27)
                        }
                        .help("Close (Esc)").accessibilityLabel("Close message")
                    }
                    .buttonStyle(MailButtonStyle(.icon)).foregroundStyle(AppPalette.textPrimary)
                    .padding(.leading, 23).padding(.trailing, 16).frame(height: 56)
                    Divider()
                    // Keep every field scrollable when Cc/Bcc, autocomplete,
                    // attachments, or link controls expand the form. The action
                    // row stays outside this scroll view so Send and Discard are
                    // always reachable at the app's minimum window height.
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 5) {
                            FromIdentityPicker(
                                identities: authenticatedFromIdentities,
                                fallbackEmail: store.activeAccountEmail,
                                selection: selectedFromIdentity,
                                onSelect: selectFromIdentity
                            )

                            Divider()

                            recipientRow(placeholder: "To", text: $to, field: .to) {
                                if !showCcBcc {
                                    Button {
                                        showCcBcc = true
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text("Cc Bcc")
                                                .mailTypography(12)
                                                .foregroundStyle(AppPalette.textMuted)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(MailButtonStyle(.row))
                                }
                            }

                            // Cc / Bcc — revealed by toggle
                            if showCcBcc {
                                recipientRow(placeholder: "Cc", text: $cc, field: .cc)
                                recipientRow(placeholder: "Bcc", text: $bcc, field: .bcc)
                            }

                            Divider()
                            TextField("Subject", text: $subject)
                                .textFieldStyle(.plain)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(AppPalette.textPrimary)
                                .padding(.vertical, 7)
                                .focused($subjectFocused)
                                .accessibilityLabel("Subject")
                                .accessibilityIdentifier("compose.subject")
                                .onSubmit { focusBodyEditor() }

                            Rectangle()
                                .fill(AppPalette.border)
                                .frame(height: 1)
                                .padding(.vertical, 4)

                            // Body editor — rich HTML (Infomaniak), themed dark to match the app.
                            // It grows with the window, but remains bounded so
                            // optional compose controls can scroll without
                            // displacing the pinned action row.
                            ComposeBodyEditor(
                                html: $bodyHTML,
                                attributes: attributes,
                                minHeight: 150,
                                onEditorReady: { editor in
                                    bodyEditor = editor
                                    ComposeChrome.applyEditorVisibility(
                                        to: editor,
                                        composeOpen: ui.overlay == .compose
                                    )
                                    editorFocus.attach(editor)
                                },
                                onEditorLoaded: { editor in
                                    editorFocus.editorDidLoad(editor)
                                }
                            )
                            .frame(height: ComposeChrome.adaptiveEditorHeight(for: height))
                            .allowsHitTesting(!isSending)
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

                            if let forwardBody {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Forwarded message")
                                        .mailTypography(12, .semibold)
                                        .foregroundStyle(AppPalette.textSecondary)
                                    Text(forwardBody.plainTextPreview)
                                        .mailTypography(12)
                                        .foregroundStyle(AppPalette.textMuted)
                                        .lineLimit(4)
                                }
                                .accessibilityIdentifier("compose.forward.quote.readonly")
                            }

                            if !attachments.isEmpty {
                                OutgoingAttachmentChips(
                                    attachments: attachments,
                                    surface: .compose,
                                    onRemove: removeAttachment,
                                    removalDisabled: isSending
                                )
                            }

                            // Inline link entry, revealed by the link toolbar button
                            if showLinkField {
                                ComposeLinkField(linkURL: $linkURL, onApply: applyLink)
                            }
                        }
                        .padding(.horizontal, 23)
                        .padding(.top, 6)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)

                    // Footer toolbar: formatting + attach + discard on left, Send on right
                    HStack(spacing: 0) {
                        ComposeFormatToolbar(
                            attributes: attributes,
                            showLinkField: $showLinkField,
                            onDiscard: discard,
                            onAttach: chooseAttachments,
                            attachmentSurface: .compose,
                            attachmentPickerDisabled: isSending
                        )

                        Spacer()

                        if let editorError = draftNotSaved ? "Draft not saved" : sendError ?? (draftLocalOnly ? "Draft saved only on this Mac. Check Gmail for other edits." : nil) {
                            Text(editorError)
                                .mailTypography(12)
                                .foregroundStyle(AppPalette.statusError)
                                .lineLimit(1)
                                .padding(.trailing, 12)
                                .accessibilityAnnouncement(editorError)
                        }

                        ComposeSendButton(isSending: isSending) { send() }
                    }
                    .padding(.horizontal, 21)
                    .padding(.vertical, 15)
                    .background(AppPalette.bgPrimary)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(AppPalette.border)
                            .frame(height: 1)
                    }
                }
                .disabled(isSending)
                .frame(width: max(1, width), height: max(1, height))
                .background(AppPalette.bgPrimary)
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(AppPalette.border) }
                .shadow(color: .black.opacity(0.22), radius: 32, y: 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { closeForAccessibilityEscape() }
        // Single seeding point when the compose overlay opens. Doing it all
        // here (rather than a separate composePrefill watcher) keeps the
        // forward / new-message / tutorial cases deterministic — a forward
        // stages composePrefill *before* flipping the overlay, so it is
        // already present when this fires.
        .onChange(of: ui.overlay) { oldOverlay, newOverlay in
            // Unhide before seeding so any focus request sees a visible editor.
            ComposeChrome.applyEditorVisibility(
                to: bodyEditor,
                composeOpen: newOverlay == .compose
            )
            if oldOverlay == .compose, newOverlay != .compose {
                composeExpanded = false
                editorFocus.cancel()
                let leavingContext = attachmentContext
                preparationLoadTask?.cancel()
                preparationLoadTask = nil
                _ = persistComposeDraft()
                if let leavingContext {
                    Task {
                        await store.cancelAttachmentPreparation(
                            accountID: leavingContext.accountID,
                            draftID: leavingContext.draftID
                        )
                    }
                }
            }
            guard newOverlay == .compose else { return }
            let restorePredecessor = draftTeardownTask
            seedComposeFields()
            // Enqueued behind this update, so it runs after the presenting
            // frame commits.
            Task { @MainActor in AppSignposts.composeOpenPresented() }
            let task = Task {
                await restoreComposeDraft(after: restorePredecessor)
            }
            preparationLoadTask = task
        }
        .onChange(of: bodyHTML) { _, newValue in
            forwardBody?.userHTML = newValue
        }
        .onChange(of: composeDraftRequest) { _, request in
            stageComposeUserMutation(request)
        }
        .confirmationDialog(
            "Send without a subject?",
            isPresented: $showEmptySubjectConfirmation,
            titleVisibility: .visible
        ) {
            Button("Send") { send(allowingEmptySubject: true) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This message has no subject.")
        }
    }
}
