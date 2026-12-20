// SPDX-License-Identifier: MIT

// Implements full-window compose, search, and Zen Mode presentations plus their shared
// scrim/action controls. Stores own mail data and backend operations; this file coordinates
// overlay-local editor, focus, validation, draft, search-query, and animation state.

import SwiftUI
import InfomaniakRichHTMLEditor
import AppKit
import UniformTypeIdentifiers

struct DraftEditorClosePlan: Equatable, Sendable {
    let latestSnapshot: DraftAutosaveSnapshot?
    let deleteDurableDraft: Bool
}

struct DraftEditorLifecycleIdentity: Equatable, Sendable {
    let accountID: String
    let draftID: String
    let slot: DraftEditorSlot
}

enum DraftEditorLifecycleLocalBoundaryResult: Equatable, Sendable {
    case durable(
        identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot?,
        sequence: UInt64
    )
    case noSnapshot(identity: DraftEditorLifecycleIdentity)
    case retired(identity: DraftEditorLifecycleIdentity)
    case recovery(
        identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot
    )
    case blocked(identity: DraftEditorLifecycleIdentity)
}

enum DraftEditorLifecycleRestoreResult: Equatable, Sendable {
    case persisted(MailDraftRestoreResult)
    case retained(DraftAutosaveSnapshot)
    case blocked
}

@MainActor
struct DraftEditorLifecycleOperations {
    let begin: (String, String, DraftEditorSlot, Bool) async -> DraftAutosaveBeginResult
    let stage: (DraftAutosaveSnapshot, DraftAutosaveSession) async -> Bool
    let flush: (DraftAutosaveSession) async -> DraftAutosaveLocalFlushResult
    let restore: (String, String) async -> MailDraftRestoreResult
    let retire: (DraftAutosaveSession, DraftAutosaveRetirementReason) async -> Bool
    let delete: (String, String) async -> Void
}

@MainActor
struct DraftEditorLifecycleTeardown {
    let localBoundary: Task<DraftEditorLifecycleLocalBoundaryResult, Never>
    let remoteCleanup: Task<Void, Never>?
}

@MainActor
enum DraftEditorLifecycleOrchestrator {
    static func freshIdentity(
        accountID: String,
        slot: DraftEditorSlot,
        prefix: String,
        uuid: UUID = UUID()
    ) -> DraftEditorLifecycleIdentity {
        DraftEditorLifecycleIdentity(
            accountID: accountID,
            draftID: "\(prefix):\(uuid.uuidString.lowercased())",
            slot: slot
        )
    }

    static func begin(
        identity: DraftEditorLifecycleIdentity,
        takeover: Bool,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        operations: DraftEditorLifecycleOperations
    ) -> Task<DraftAutosaveSession?, Never> {
        Task { @MainActor in
            _ = await predecessor?.value
            switch await operations.begin(
                identity.accountID,
                identity.draftID,
                identity.slot,
                takeover
            ) {
            case .opened(let session), .alreadyOpen(let session):
                return session.key == DraftAutosaveKey(
                    accountID: identity.accountID,
                    draftID: identity.draftID
                ) ? session : nil
            case .terminal, .unavailable:
                return nil
            }
        }
    }

    static func stage(
        _ snapshot: DraftAutosaveSnapshot,
        in sessionTask: Task<DraftAutosaveSession?, Never>,
        operations: DraftEditorLifecycleOperations
    ) -> Task<Bool, Never> {
        Task { @MainActor in
            guard let session = await sessionTask.value,
                  session.key.draftID == snapshot.request.draftID else { return false }
            return await operations.stage(snapshot, session)
        }
    }

    static func restore(
        identity: DraftEditorLifecycleIdentity,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        operations: DraftEditorLifecycleOperations
    ) -> Task<DraftEditorLifecycleRestoreResult, Never> {
        Task { @MainActor in
            if let boundary = await predecessor?.value {
                switch boundary {
                case .recovery(let predecessorIdentity, let snapshot)
                    where predecessorIdentity == identity:
                    return .retained(snapshot)
                case .blocked(let predecessorIdentity) where predecessorIdentity == identity:
                    return .blocked
                case .retired(let predecessorIdentity) where predecessorIdentity == identity:
                    return .blocked
                default:
                    break
                }
            }
            return .persisted(await operations.restore(identity.draftID, identity.accountID))
        }
    }

    static func cleanupDiscardStaging(
        identity: DraftEditorLifecycleIdentity?,
        after localBoundary: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        cleanup: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            guard let identity,
                  await localBoundary?.value == .retired(identity: identity)
            else { return }
            await cleanup()
        }
    }

    static func close(
        plan: DraftEditorClosePlan,
        identity: DraftEditorLifecycleIdentity,
        sessionTask: Task<DraftAutosaveSession?, Never>?,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?,
        operations: DraftEditorLifecycleOperations
    ) -> DraftEditorLifecycleTeardown {
        let localBoundary = Task<DraftEditorLifecycleLocalBoundaryResult, Never> { @MainActor in
            _ = await predecessor?.value
            guard !Task.isCancelled else {
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
            guard let session = await sessionTask?.value else {
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
            if let snapshot = plan.latestSnapshot {
                guard await operations.stage(snapshot, session) else {
                    return await retryAfterTakeover(
                        plan: plan,
                        identity: identity,
                        operations: operations
                    )
                }
            }
            guard !Task.isCancelled else {
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
            let flushResult = await operations.flush(session)
            if let boundary = validBoundary(
                for: flushResult,
                identity: identity,
                snapshot: plan.latestSnapshot
            ) {
                return await finish(
                    boundary,
                    plan: plan,
                    identity: identity,
                    session: session,
                    operations: operations
                )
            }
            switch flushResult {
            case .failed:
                guard !Task.isCancelled else {
                    return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
                }
                let retryResult = await operations.flush(session)
                guard let boundary = validBoundary(
                    for: retryResult,
                    identity: identity,
                    snapshot: plan.latestSnapshot
                ) else {
                    return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
                }
                return await finish(
                    boundary,
                    plan: plan,
                    identity: identity,
                    session: session,
                    operations: operations
                )
            case .inactive, .noSnapshot:
                return await retryAfterTakeover(
                    plan: plan,
                    identity: identity,
                    operations: operations
                )
            case .durable:
                return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
            }
        }
        let remoteCleanup: Task<Void, Never>? = plan.deleteDurableDraft
            ? Task { @MainActor in
                guard await localBoundary.value == .retired(identity: identity) else { return }
                await operations.delete(identity.draftID, identity.accountID)
            }
            : nil
        return DraftEditorLifecycleTeardown(
            localBoundary: localBoundary,
            remoteCleanup: remoteCleanup
        )
    }

    private static func retryAfterTakeover(
        plan: DraftEditorClosePlan,
        identity: DraftEditorLifecycleIdentity,
        operations: DraftEditorLifecycleOperations
    ) async -> DraftEditorLifecycleLocalBoundaryResult {
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        let session: DraftAutosaveSession
        switch await operations.begin(
            identity.accountID,
            identity.draftID,
            identity.slot,
            true
        ) {
        case .opened(let opened), .alreadyOpen(let opened):
            session = opened
        case .terminal, .unavailable:
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        guard session.key == DraftAutosaveKey(
            accountID: identity.accountID,
            draftID: identity.draftID
        ) else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        if let snapshot = plan.latestSnapshot {
            guard await operations.stage(snapshot, session) else {
                return .recovery(identity: identity, snapshot: snapshot)
            }
        }
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        let flushResult = await operations.flush(session)
        guard let boundary = validBoundary(
            for: flushResult,
            identity: identity,
            snapshot: plan.latestSnapshot
        ) else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        return await finish(
            boundary,
            plan: plan,
            identity: identity,
            session: session,
            operations: operations
        )
    }

    private static func validBoundary(
        for flushResult: DraftAutosaveLocalFlushResult,
        identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot?
    ) -> DraftEditorLifecycleLocalBoundaryResult? {
        switch flushResult {
        case .durable(let sequence):
            return .durable(
                identity: identity,
                snapshot: snapshot,
                sequence: sequence
            )
        case .noSnapshot where snapshot == nil:
            return .noSnapshot(identity: identity)
        case .noSnapshot, .failed, .inactive:
            return nil
        }
    }

    private static func finish(
        _ boundary: DraftEditorLifecycleLocalBoundaryResult,
        plan: DraftEditorClosePlan,
        identity: DraftEditorLifecycleIdentity,
        session: DraftAutosaveSession,
        operations: DraftEditorLifecycleOperations
    ) async -> DraftEditorLifecycleLocalBoundaryResult {
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        guard plan.deleteDurableDraft else { return boundary }
        let retired = await operations.retire(session, .delete)
        guard !Task.isCancelled else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        guard retired else {
            return recoveryResult(for: identity, snapshot: plan.latestSnapshot)
        }
        return .retired(identity: identity)
    }

    private static func recoveryResult(
        for identity: DraftEditorLifecycleIdentity,
        snapshot: DraftAutosaveSnapshot?
    ) -> DraftEditorLifecycleLocalBoundaryResult {
        if let snapshot {
            return .recovery(identity: identity, snapshot: snapshot)
        }
        return .blocked(identity: identity)
    }
}

struct DraftEditorRevisionState: Sendable {
    private enum Restoration: Sendable {
        case pending
        case resolved
        case failed
        case superseded
    }

    private(set) var revision: UInt64 = 0
    private(set) var latestSnapshot: DraftAutosaveSnapshot?
    private(set) var isClosed = false
    private var baseline: DraftSaveRequest?
    private var restoration: Restoration = .pending

    init(
        baseline: DraftSaveRequest? = nil,
        restorationPending: Bool = true
    ) {
        self.baseline = baseline
        restoration = restorationPending ? .pending : .resolved
    }

    var canAcceptRestoration: Bool {
        !isClosed && revision == 0 && restoration == .pending
    }

    mutating func reset(
        baseline: DraftSaveRequest,
        restorationPending: Bool
    ) {
        self = DraftEditorRevisionState(
            baseline: baseline,
            restorationPending: restorationPending
        )
    }

    @discardableResult
    mutating func establishProgrammaticBaseline(_ request: DraftSaveRequest) -> Bool {
        guard !isClosed, revision == 0 else { return false }
        baseline = request
        return true
    }

    @discardableResult
    mutating func acceptRestoration(_ request: DraftSaveRequest) -> Bool {
        guard canAcceptRestoration else { return false }
        baseline = request
        restoration = .resolved
        return true
    }

    mutating func failRestoration() {
        guard restoration == .pending else { return }
        restoration = .failed
    }

    mutating func supersede() {
        isClosed = true
        if restoration == .pending || restoration == .failed {
            restoration = .superseded
        }
    }

    @discardableResult
    mutating func recordUserMutation(
        _ request: DraftSaveRequest
    ) -> DraftAutosaveSnapshot? {
        guard !isClosed, request != baseline else { return nil }
        baseline = request
        revision &+= 1
        if restoration == .pending || restoration == .failed {
            restoration = .superseded
        }
        let snapshot = DraftAutosaveSnapshot(request: request, revision: revision)
        latestSnapshot = snapshot
        return snapshot
    }

    mutating func close(
        isEmpty: Bool,
        forceDelete: Bool = false
    ) -> DraftEditorClosePlan {
        isClosed = true
        let closeSnapshot: DraftAutosaveSnapshot?
        if forceDelete {
            closeSnapshot = nil
        } else if let latestSnapshot {
            closeSnapshot = latestSnapshot
        } else if !isEmpty, let baseline {
            closeSnapshot = DraftAutosaveSnapshot(request: baseline, revision: 0)
        } else {
            closeSnapshot = nil
        }
        return DraftEditorClosePlan(
            latestSnapshot: closeSnapshot,
            deleteDurableDraft: forceDelete
                || (isEmpty && revision == 0 && restoration == .resolved)
        )
    }
}

struct OverlayScrim<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZenMetrics.cardRadius, style: .continuous)
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea().onTapGesture(perform: onClose)
            content
                .background(ZenPalette.bgPrimary)
                .clipShape(shape)
                .overlay { shape.strokeBorder(ZenPalette.border).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.24), radius: 24, y: 10)
                .zenPanelEntrance()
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
    @State private var to = ""
    @State private var cc = ""
    @State private var bcc = ""
    @State private var subject = ""
    @State private var bodyHTML = ""
    @State private var showCcBcc = false
    @StateObject private var attributes = TextAttributes()
    @State private var showLinkField = false
    @State private var linkURL = ""
    @State private var sendError: String?
    @State private var isSending = false
    @State private var seededBodyHTML = ""
    @State private var composeBodyProvenance: ComposeDraftBodyProvenance = .machineSeed
    @State private var attachments: [OutgoingAttachment] = []
    @State private var composeAccountID: String?
    @State private var composeDraftID = "compose:new"
    @State private var activeComposeIdentity: DraftEditorLifecycleIdentity?
    @State private var resumableComposeIdentity: DraftEditorLifecycleIdentity?
    @State private var composeRestoresPersistedDraft = false
    @State private var composeLoadsPreparedForward = false
    @State private var composeGeneration = UUID()
    @State private var removedAttachmentIDs: Set<OutgoingAttachment.ID> = []
    @State private var preparationLoadTask: Task<Void, Never>?
    @State private var attachmentPreparationFailed = false
    @State private var forwardBody: ComposeForwardBodyState?
    @State private var selectedFromIdentity: SendAsIdentity?
    @State private var injectedSignatureFooter: String?
    @State private var showEmptySubjectConfirmation = false
    @State private var draftRevisionState = DraftEditorRevisionState()
    @State private var draftSession: DraftAutosaveSession?
    @State private var draftSessionTask: Task<DraftAutosaveSession?, Never>?
    @State private var draftTeardownTask: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    @State private var draftStatusTask: Task<Void, Never>?
    @State private var draftNotSaved = false
    @State private var draftLocalOnly = false

    // Recipient autocomplete: which field is focused, and the suggestions for
    // the fragment being typed in it.
    private enum RecipientField: Hashable { case to, cc, bcc }
    @FocusState private var focusedRecipientField: RecipientField?
    @FocusState private var subjectFocused: Bool
    @State private var suggestions: [Contact] = []
    @State private var selectedSuggestionIndex = 0
    @State private var bodyEditor: RichHTMLEditorView?
    @State private var editorFocus = ComposeEditorFocusCoordinator()

    static func requiresEmptySubjectConfirmation(_ subject: String) -> Bool {
        subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var authenticatedFromIdentities: [SendAsIdentity] {
        SendAsIdentitySelection.authenticatedIdentities(
            gmailIdentities: settings.identities,
            accountEmail: store.activeAccountEmail
        )
    }

    private static let focusEditorScript = """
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
                    .buttonStyle(ZenButtonStyle(.icon)).foregroundStyle(ZenPalette.textPrimary)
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
                                                .zenTypography(12)
                                                .foregroundStyle(ZenPalette.textMuted)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(ZenButtonStyle(.row))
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
                                .foregroundStyle(ZenPalette.textPrimary)
                                .padding(.vertical, 7)
                                .focused($subjectFocused)
                                .accessibilityLabel("Subject")
                                .accessibilityIdentifier("compose.subject")
                                .onSubmit { focusBodyEditor() }


                            Rectangle()
                                .fill(ZenPalette.border)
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
                                        .zenTypography(12, .semibold)
                                        .foregroundStyle(ZenPalette.textSecondary)
                                    Text(forwardBody.plainTextPreview)
                                        .zenTypography(12)
                                        .foregroundStyle(ZenPalette.textMuted)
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
                                .zenTypography(12)
                                .foregroundStyle(ZenPalette.statusError)
                                .lineLimit(1)
                                .padding(.trailing, 12)
                                .accessibilityAnnouncement(editorError)
                        }

                        ComposeSendButton(isSending: isSending) { send() }
                    }
                    .padding(.horizontal, 21)
                    .padding(.vertical, 15)
                    .background(ZenPalette.bgPrimary)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(ZenPalette.border)
                            .frame(height: 1)
                    }
                }
                .disabled(isSending)
                .frame(width: max(1, width), height: max(1, height))
                .background(ZenPalette.bgPrimary)
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(ZenPalette.border) }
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
            Task { @MainActor in ZenSignposts.composeOpenPresented() }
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

    // A single recipient row — plain TextField with contact autocomplete and
    // optional trailing content. Suggestions render inline under the focused
    // field; clicking one completes the fragment being typed.
    @ViewBuilder
    private func recipientRow(
        placeholder: String,
        text: Binding<String>,
        field: RecipientField,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(placeholder).zenTypography(13).foregroundStyle(ZenPalette.textMuted)
                    .frame(width: 46, alignment: .leading)
                TextField("", text: text)
                    .textFieldStyle(.plain)
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .frame(minHeight: 32)
                    .focused($focusedRecipientField, equals: field)
                    .accessibilityIdentifier("compose.\(placeholder.lowercased())")
                    .task(id: "\(text.wrappedValue)|\(String(describing: focusedRecipientField))") {
                        guard focusedRecipientField == field else {
                            suggestions = []
                            return
                        }
                        let request = RecipientAutocompleteRequest(text: text.wrappedValue)
                        // Keep what still matches while the debounced lookup runs.
                        suggestions = RecipientSuggestionFilter.retained(suggestions, matching: request.token)
                        if !suggestions.indices.contains(selectedSuggestionIndex) { selectedSuggestionIndex = 0 }
                        try? await Task.sleep(for: .milliseconds(150)) // debounce typing
                        guard !Task.isCancelled,
                              request.isCurrent(
                                text: text.wrappedValue,
                                isFocused: focusedRecipientField == field
                              )
                        else { return }
                        let matches = await store.contactSuggestions(for: request.token)
                        guard !Task.isCancelled,
                              request.isCurrent(
                                text: text.wrappedValue,
                                isFocused: focusedRecipientField == field
                              )
                        else { return }
                        suggestions = matches
                        selectedSuggestionIndex = 0
                    }
                    .onSubmit {
                        if acceptSelectedSuggestion(into: text) {
                            advanceAfterRecipient(field)
                        } else {
                            advanceAfterRecipient(field)
                        }
                    }
                trailing()
            }

            if focusedRecipientField == field && !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, contact in
                        Button {
                            text.wrappedValue = RecipientParsing.completing(text.wrappedValue, with: contact.email)
                            suggestions = []
                            selectedSuggestionIndex = 0
                            advanceAfterRecipient(field)
                        } label: {
                            HStack(spacing: 8) {
                                if let name = contact.name, !name.isEmpty {
                                    Text(name)
                                        .zenTypography(12, .medium)
                                        .foregroundStyle(ZenPalette.textPrimary)
                                }
                                Text(contact.email)
                                    .zenTypography(12)
                                    .foregroundStyle(ZenPalette.textMuted)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(index == selectedSuggestionIndex ? ZenPalette.bgHover : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(contact.name.map { "\($0), \(contact.email)" } ?? contact.email)
                        .accessibilityAddTraits(index == selectedSuggestionIndex ? .isSelected : [])
                        .onHover { hovering in
                            if hovering { selectedSuggestionIndex = index }
                        }
                    }
                }
                .padding(4)
                .background(ZenPalette.menuSurface, in: RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
                .overlay { RoundedRectangle(cornerRadius: ZenMetrics.radiusSm).stroke(ZenPalette.border) }
            }
        }
    }

    private func acceptSelectedSuggestion(into text: Binding<String>) -> Bool {
        guard let contact = suggestions[safe: selectedSuggestionIndex] ?? suggestions.first else {
            return false
        }
        text.wrappedValue = RecipientParsing.completing(text.wrappedValue, with: contact.email)
        suggestions = []
        selectedSuggestionIndex = 0
        return true
    }

    private func advanceAfterRecipient(_ field: RecipientField) {
        switch field {
        case .to:
            focusedRecipientField = nil
            subjectFocused = true
        case .cc:
            focusedRecipientField = .bcc
        case .bcc:
            focusedRecipientField = nil
            subjectFocused = true
        }
    }

    /// Validate the form, hand the email to the backend, and reset on success.
    /// Failures keep the draft on screen with the error next to Send.
    private func send(allowingEmptySubject: Bool = false) {
        guard !isSending else { return }
        for field in [to, cc, bcc] {
            if let bad = RecipientParsing.firstInvalid(in: field) {
                sendError = "Invalid address: \(bad)"
                return
            }
        }
        let toEmails = RecipientParsing.parse(to)
        guard !toEmails.isEmpty else {
            sendError = "Add at least one recipient"
            return
        }
        guard let fromIdentity = SendAsIdentitySelection.canonicalSelection(
            selectedFromIdentity,
            in: authenticatedFromIdentities
        ) else {
            sendError = "Choose an authenticated From address"
            return
        }
        if !allowingEmptySubject, Self.requiresEmptySubjectConfirmation(subject) {
            showEmptySubjectConfirmation = true
            return
        }
        sendError = nil
        isSending = true
        guard let context = attachmentContext else {
            isSending = false
            sendError = "Send failed: No account selected"
            return
        }
        let capture = ComposeSendCapture(
            context: context,
            to: toEmails,
            cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc),
            subject: subject,
            bodyHTML: bodyHTML,
            fromIdentity: fromIdentity
        )
        guard store.beginComposeSend(context) else {
            isSending = false
            return
        }
        ComposeEditorFocus.endEditing(bodyEditor?.webView)
        let pendingPreparation = preparationLoadTask
        Task {
            defer {
                store.finishComposeSend(capture.context)
                _ = ComposeSendOwnership.applyIfCurrent(
                    captured: capture.context,
                    current: attachmentContext,
                    overlayOpen: ui.overlay == .compose
                ) { isSending = false }
            }
            do {
                let attachmentSnapshot = await ComposeAttachmentSendSnapshot.capture(
                    after: pendingPreparation,
                    attachments: { attachments }
                )
                guard !attachmentPreparationFailed else { throw OutgoingAttachmentError.unavailable }
                guard ui.overlay == .compose,
                      let currentContext = attachmentContext,
                      capture.context.matches(currentContext)
                else { throw CancellationError() }
                let email = capture.email(forwardBody: forwardBody, attachments: attachmentSnapshot)
                _ = try await store.sendWithUndo(
                    email,
                    accountID: capture.context.accountID,
                    delaySeconds: settings.undoSendDelaySeconds
                )
                _ = ComposeSendOwnership.applyIfCurrent(
                    captured: capture.context,
                    current: attachmentContext,
                    overlayOpen: ui.overlay == .compose
                ) {
                    supersedeComposeDraftLifecycle()
                    resetFields()
                    ui.closeOverlay()
                }
            } catch {
                _ = ComposeSendOwnership.applyIfCurrent(
                    captured: capture.context,
                    current: attachmentContext,
                    overlayOpen: ui.overlay == .compose
                ) {
                    isSending = false
                    sendError = "Send failed: \(error.localizedDescription)"
                    _ = ComposeEditorFocus.restoreEditing(bodyEditor)
                }
            }
        }
    }

    private func resetFields() {
        preparationLoadTask?.cancel()
        preparationLoadTask = nil
        to = ""; cc = ""; bcc = ""; subject = ""; bodyHTML = ""
        showCcBcc = false; showLinkField = false; linkURL = ""; sendError = nil
        suggestions = []; selectedSuggestionIndex = 0
        seededBodyHTML = ""
        composeBodyProvenance = .machineSeed
        attachments = []
        removedAttachmentIDs = []
        attachmentPreparationFailed = false
        forwardBody = nil
        selectedFromIdentity = nil
        injectedSignatureFooter = nil
        showEmptySubjectConfirmation = false
        isSending = false
        composeAccountID = nil
        composeDraftID = "compose:new"
        activeComposeIdentity = nil
        composeRestoresPersistedDraft = false
        composeLoadsPreparedForward = false
        focusToField()
    }

    private func seedComposeFields() {
        resetFields()
        composeGeneration = UUID()

        if store.isTutorialMode {
            composeAccountID = store.composeAccountID
            to = "friend@example.com"
            subject = "Hello from SwiftMail"
            selectedFromIdentity = SendAsIdentitySelection.defaultIdentity(in: authenticatedFromIdentities)
            startComposeDraftSession(restorationPending: false)
            focusBodyEditor()
            return
        }

        if let prefill = store.composePrefill {
            composeAccountID = prefill.accountID ?? store.composeAccountID
            if let accountID = composeAccountID {
                let draftID = prefill.draftID == "compose:new"
                    ? DraftEditorLifecycleOrchestrator.freshIdentity(
                        accountID: accountID,
                        slot: .compose,
                        prefix: "compose"
                    ).draftID
                    : prefill.draftID
                activeComposeIdentity = DraftEditorLifecycleIdentity(
                    accountID: accountID,
                    draftID: draftID,
                    slot: .compose
                )
                composeDraftID = draftID
            }
            if let draft = prefill.draft {
                to = draft.to.joined(separator: ", ")
                cc = draft.cc.joined(separator: ", ")
                bcc = draft.bcc.joined(separator: ", ")
                subject = draft.subject
                bodyHTML = draft.bodyHTML
                seededBodyHTML = draft.bodyHTML
                composeBodyProvenance = .persisted
                attachments = draft.attachments
                showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
                selectedFromIdentity = SendAsIdentitySelection.canonicalSelection(
                    prefill.fromIdentity,
                    in: authenticatedFromIdentities
                ) ?? SendAsIdentitySelection.defaultIdentity(in: authenticatedFromIdentities)
                injectedSignatureFooter = nil
                composeRestoresPersistedDraft = true
                store.composePrefill = nil
                startComposeDraftSession(restorationPending: true)
                focusToField()
                return
            }
            to = prefill.to.joined(separator: ", ")
            cc = prefill.cc.joined(separator: ", ")
            showCcBcc = !prefill.cc.isEmpty
            subject = prefill.subject
            seedSelectedIdentityAndBody()
            forwardBody = ComposeForwardBodyState(
                userHTML: bodyHTML,
                quotedHTML: prefill.bodyHTML,
                plainTextPreview: prefill.bodyPreview
            )
            composeLoadsPreparedForward = prefill.draftID.hasPrefix("forward:")
            store.composePrefill = nil
            startComposeDraftSession(restorationPending: composeLoadsPreparedForward)
            return
        }

        composeAccountID = store.composeAccountID
        if let accountID = composeAccountID {
            let identity: DraftEditorLifecycleIdentity
            if let resumableComposeIdentity,
               resumableComposeIdentity.accountID == accountID {
                identity = resumableComposeIdentity
                composeRestoresPersistedDraft = true
            } else {
                identity = DraftEditorLifecycleOrchestrator.freshIdentity(
                    accountID: accountID,
                    slot: .compose,
                    prefix: "compose"
                )
            }
            activeComposeIdentity = identity
            composeDraftID = identity.draftID
        }

        seedSelectedIdentityAndBody()
        startComposeDraftSession(restorationPending: composeRestoresPersistedDraft)
        focusToField()
    }

    private func seedSelectedIdentityAndBody() {
        selectedFromIdentity = SendAsIdentitySelection.defaultIdentity(in: authenticatedFromIdentities)
        let signatureHTML = selectedFromIdentity?.signatureHTML ?? settings.primarySignatureHTML
        injectedSignatureFooter = ComposeChrome.signatureFooter(
            signatureHTML: signatureHTML
        )
        seededBodyHTML = ComposeChrome.composeInitialContent(
            signatureHTML: signatureHTML
        )
        bodyHTML = seededBodyHTML
    }

    private func selectFromIdentity(_ identity: SendAsIdentity) {
        guard let identity = SendAsIdentitySelection.canonicalSelection(
            identity,
            in: authenticatedFromIdentities
        ) else { return }
        guard identity.id.caseInsensitiveCompare(selectedFromIdentity?.id ?? "") != .orderedSame else { return }
        let replacementFooter = ComposeChrome.signatureFooter(
            signatureHTML: identity.signatureHTML
        )
        selectedFromIdentity = identity
        guard let replacement = ComposeChrome.replacingSignatureFooter(
            in: bodyHTML,
            injectedFooter: injectedSignatureFooter,
            replacementFooter: replacementFooter
        ) else {
            // The user edited the injected signature. Keep their HTML intact
            // and stop treating any suffix as machine-owned on later changes.
            injectedSignatureFooter = nil
            return
        }
        bodyHTML = replacement
        forwardBody?.userHTML = replacement
        seededBodyHTML = replacement
        injectedSignatureFooter = replacementFooter
        draftRevisionState.establishProgrammaticBaseline(composeDraftRequest)
    }

    private var composeDraftRequest: DraftSaveRequest {
        ComposeDraftPersistenceCapture(
            accountID: composeAccountID ?? "",
            draftID: composeDraftID
        ).request(
            to: RecipientParsing.parse(to),
            cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc),
            subject: subject,
            bodyHTML: currentDraftBodyHTML,
            attachments: attachments
        )
    }

    @MainActor
    private var draftLifecycleOperations: DraftEditorLifecycleOperations {
        DraftEditorLifecycleOperations(
            begin: { accountID, draftID, slot, takeover in
                await store.beginDraftAutosave(
                    accountID: accountID,
                    draftID: draftID,
                    slot: slot,
                    takeover: takeover
                )
            },
            stage: { snapshot, session in
                await store.stageDraftAutosave(snapshot, in: session)
            },
            flush: { session in
                await store.flushDraftAutosave(session)
            },
            restore: { draftID, accountID in
                await store.restoreDraft(id: draftID, accountID: accountID)
            },
            retire: { session, reason in
                await store.retireDraftAutosave(session, reason: reason)
            },
            delete: { draftID, accountID in
                _ = await store.deleteDraft(id: draftID, accountID: accountID).value
            }
        )
    }

    private func startComposeDraftSession(restorationPending: Bool) {
        let baseline = composeDraftRequest
        draftRevisionState.reset(
            baseline: baseline,
            restorationPending: restorationPending
        )
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        draftNotSaved = false
        draftLocalOnly = false
        guard !store.isTutorialMode,
              let identity = activeComposeIdentity else {
            draftSessionTask = nil
            return
        }

        let generation = composeGeneration
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: draftTeardownTask,
            operations: draftLifecycleOperations
        )
        draftSessionTask = sessionTask
        Task { @MainActor in
            guard let session = await sessionTask.value,
                  composeGeneration == generation,
                  ui.overlay == .compose,
                  !draftRevisionState.isClosed,
                  activeComposeIdentity == identity,
                  session.key.draftID == identity.draftID else { return }
            draftSession = session
            observeComposeDraftStatus(session, generation: generation)
        }
    }

    private func stageComposeUserMutation(_ request: DraftSaveRequest) {
        guard !store.isTutorialMode,
              let snapshot = draftRevisionState.recordUserMutation(request),
              let sessionTask = draftSessionTask else { return }
        _ = DraftEditorLifecycleOrchestrator.stage(
            snapshot,
            in: sessionTask,
            operations: draftLifecycleOperations
        )
    }

    private func observeComposeDraftStatus(
        _ session: DraftAutosaveSession,
        generation: UUID
    ) {
        draftStatusTask?.cancel()
        draftStatusTask = Task { @MainActor in
            let statuses = await store.observeDraftAutosaveStatus(for: session)
            for await status in statuses {
                guard !Task.isCancelled,
                      composeGeneration == generation,
                      draftSession == session else { return }
                switch status {
                case .localSaveFailed:
                    draftNotSaved = true
                case .localSaveRecovered:
                    draftNotSaved = false
                case .remoteSave(let saved):
                    draftLocalOnly = !saved
                }
            }
        }
    }

    @MainActor
    private func restoreComposeDraft(
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    ) async {
        let generation = composeGeneration
        let identity = activeComposeIdentity
        let restoresPersistedDraft = composeRestoresPersistedDraft
        let loadsPreparedForward = composeLoadsPreparedForward
        guard !store.isTutorialMode else { return }
        if loadsPreparedForward {
            _ = await predecessor?.value
            await loadPreparedAttachments()
            return
        }
        guard restoresPersistedDraft, let identity else { return }
        let result = await DraftEditorLifecycleOrchestrator.restore(
            identity: identity,
            after: predecessor,
            operations: draftLifecycleOperations
        ).value
        guard ui.overlay == .compose,
              composeGeneration == generation,
              activeComposeIdentity == identity
        else { return }
        switch result {
        case .persisted(.success(let draft)):
            guard draftRevisionState.canAcceptRestoration else { return }
            if let draft {
                to = draft.to.joined(separator: ", ")
                cc = draft.cc.joined(separator: ", ")
                bcc = draft.bcc.joined(separator: ", ")
                subject = draft.subject
                bodyHTML = draft.bodyHTML
                composeBodyProvenance = .persisted
                showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
                attachments = draft.attachments
            }
            _ = draftRevisionState.acceptRestoration(composeDraftRequest)
        case .persisted(.localFailure), .blocked:
            draftRevisionState.failRestoration()
        case .retained(let snapshot):
            guard draftRevisionState.canAcceptRestoration,
                  snapshot.request.draftID == identity.draftID else { return }
            let draft = snapshot.request
            to = draft.to.joined(separator: ", ")
            cc = draft.cc.joined(separator: ", ")
            bcc = draft.bcc.joined(separator: ", ")
            subject = draft.subject
            bodyHTML = draft.bodyHTML
            composeBodyProvenance = .persisted
            showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
            attachments = draft.attachments
            _ = draftRevisionState.acceptRestoration(composeDraftRequest)
        }
    }

    @discardableResult
    private func persistComposeDraft(
        forceDelete: Bool = false
    ) -> Task<DraftEditorLifecycleLocalBoundaryResult, Never>? {
        guard !store.isTutorialMode else { return nil }
        guard let identity = activeComposeIdentity else { return nil }
        guard !draftRevisionState.isClosed else { return draftTeardownTask }
        let close = draftRevisionState.close(
            isEmpty: !hasComposeUserContent,
            forceDelete: forceDelete
        )
        let sessionTask = draftSessionTask
        let predecessor = draftTeardownTask
        if close.deleteDurableDraft {
            if resumableComposeIdentity == identity {
                resumableComposeIdentity = nil
            }
        } else {
            resumableComposeIdentity = identity
        }
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: close,
            identity: identity,
            sessionTask: sessionTask,
            after: predecessor,
            operations: draftLifecycleOperations
        )
        draftTeardownTask = teardown.localBoundary
        return teardown.localBoundary
    }

    private func supersedeComposeDraftLifecycle() {
        draftRevisionState.supersede()
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        draftSessionTask = nil
        draftNotSaved = false
        draftLocalOnly = false
        activeComposeIdentity = nil
        resumableComposeIdentity = nil
        composeGeneration = UUID()
    }

    private var hasComposeUserContent: Bool {
        ComposeDraftPersistenceCapture.hasPersistedUserContent(
            composeDraftRequest,
            machineSeedBodyHTML: seededBodyHTML,
            bodyProvenance: composeBodyProvenance
        )
    }

    /// The canonical body persisted by every compose/forward draft path.
    /// `bodyHTML` is exclusively user-owned; the prepared quote is appended
    /// without reprocessing either section.
    private var currentDraftBodyHTML: String {
        forwardBody?.outgoingHTML(userHTML: bodyHTML) ?? bodyHTML
    }

    @MainActor
    private func loadPreparedAttachments() async {
        guard let context = attachmentContext else { return }
        do {
            let prepared = try await store.consumePreparedForward(
                accountID: context.accountID,
                draftID: context.draftID
            )
            guard ui.overlay == .compose,
                  let currentContext = attachmentContext,
                  context.matches(currentContext)
            else {
                await store.discardOutgoingAttachments(
                    prepared.attachments,
                    accountID: context.accountID,
                    draftID: context.draftID
                )
                return
            }
            guard draftRevisionState.canAcceptRestoration else {
                await store.discardOutgoingAttachments(
                    prepared.attachments,
                    accountID: context.accountID,
                    draftID: context.draftID
                )
                return
            }
            let merged = try await ComposeAttachmentBatchApplication.apply(
                current: attachments,
                additions: prepared.attachments,
                removedIDs: removedAttachmentIDs,
                discardAdditions: { additions in
                    await store.discardOutgoingAttachments(
                        additions,
                        accountID: context.accountID,
                        draftID: context.draftID
                    )
                }
            )
            let rejected = prepared.attachments.filter { removedAttachmentIDs.contains($0.id) }
            if !prepared.quotedHTML.isEmpty {
                forwardBody?.replaceMachineQuote(
                    html: prepared.quotedHTML,
                    plainTextPreview: prepared.plainTextPreview
                )
            }
            attachments = merged
            await store.discardOutgoingAttachments(
                rejected,
                accountID: context.accountID,
                draftID: context.draftID
            )
            _ = draftRevisionState.acceptRestoration(composeDraftRequest)
        } catch {
            guard ui.overlay == .compose,
                  let currentContext = attachmentContext,
                  context.matches(currentContext)
            else { return }
            draftRevisionState.failRestoration()
            attachmentPreparationFailed = true
            sendError = "Attachment failed: \(error.localizedDescription)"
        }
    }

    private func chooseAttachments() {
        guard !isSending else { return }
        let panel = NSOpenPanel()
        let descriptor = OutgoingAttachmentAccessibility.openPanel(for: .compose)
        panel.title = descriptor.title
        panel.prompt = descriptor.prompt
        panel.message = descriptor.message
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK else { return }
        ingest(panel.urls)
    }

    private var attachmentDropDescriptor: OutgoingAttachmentControlDescriptor {
        OutgoingAttachmentAccessibility.dropTarget(for: .compose, isEnabled: !isSending)
    }

    private func ingest(_ urls: [URL]) {
        guard !isSending else { return }
        guard let context = attachmentContext else {
            sendError = "No account selected"
            return
        }
        Task {
            do {
                let added = try await store.stageOutgoingFiles(
                    urls,
                    existing: attachments,
                    accountID: context.accountID,
                    draftID: context.draftID
                )
                guard ui.overlay == .compose,
                      !isSending,
                      let currentContext = attachmentContext,
                      context.matches(currentContext)
                else {
                    await store.discardOutgoingAttachments(
                        added,
                        accountID: context.accountID,
                        draftID: context.draftID
                    )
                    return
                }
                attachments = try await ComposeAttachmentBatchApplication.apply(
                    current: attachments,
                    additions: added,
                    discardAdditions: { additions in
                        await store.discardOutgoingAttachments(
                            additions,
                            accountID: context.accountID,
                            draftID: context.draftID
                        )
                    }
                )
                sendError = nil
            } catch {
                guard !isSending else { return }
                _ = ComposeSendOwnership.applyIfCurrent(
                    captured: context,
                    current: attachmentContext,
                    overlayOpen: ui.overlay == .compose
                ) {
                    sendError = "Attachment failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func discard() {
        guard !isSending else { return }
        let context = attachmentContext
        let identity = activeComposeIdentity
        preparationLoadTask?.cancel()
        preparationLoadTask = nil
        let localBoundary = persistComposeDraft(forceDelete: true)
        composeGeneration = UUID()
        attachments = []
        to = ""; cc = ""; bcc = ""; subject = ""; bodyHTML = seededBodyHTML
        if store.isTutorialMode {
            // Match Escape recovery: a tutorial discard must return to the C
            // step instead of leaving Send Compose with no visible editor.
            store.tutorialCancelEditor()
        }
        ui.closeOverlay()
        if let context {
            _ = DraftEditorLifecycleOrchestrator.cleanupDiscardStaging(
                identity: identity,
                after: localBoundary
            ) {
                await store.discardOutgoingDraftStaging(
                    accountID: context.accountID,
                    draftID: context.draftID
                )
            }
        }
    }

    private func closeForAccessibilityEscape() {
        guard !isSending else { return }
        if store.isTutorialMode {
            store.tutorialCancelEditor()
        }
        ui.closeOverlay()
    }

    private var attachmentContext: ComposeAttachmentCompletionContext? {
        guard let composeAccountID else { return nil }
        return ComposeAttachmentCompletionContext(
            generation: composeGeneration,
            accountID: composeAccountID,
            draftID: composeDraftID
        )
    }

    private func removeAttachment(_ attachment: OutgoingAttachment) {
        guard !isSending,
              let index = attachments.firstIndex(where: { $0.id == attachment.id })
        else { return }
        attachments.remove(at: index)
        removedAttachmentIDs.insert(attachment.id)
    }

    private func focusToField() {
        let generation = composeGeneration
        subjectFocused = false
        DispatchQueue.main.async {
            guard ui.overlay == .compose, composeGeneration == generation else { return }
            focusedRecipientField = .to
        }
    }

    private func focusBodyEditor() {
        let generation = composeGeneration
        focusedRecipientField = nil
        subjectFocused = false
        editorFocus.requestFocus(script: Self.focusEditorScript) {
            ComposeSendOwnership.applyIfCurrent(
                captured: focusContext(for: generation),
                current: focusContext(for: composeGeneration),
                overlayOpen: ui.overlay == .compose
            ) {}
        }
    }

    private func focusContext(
        for generation: UUID
    ) -> ComposeAttachmentCompletionContext {
        // Tutorial compose has no account, but still needs generation-owned
        // editor focus. Empty is a local focus sentinel, never an engine scope.
        ComposeAttachmentCompletionContext(
            generation: generation,
            accountID: composeAccountID ?? "",
            draftID: composeDraftID
        )
    }

    private func applyLink() {
        if let url = ComposeChrome.normalizedURL(from: linkURL) {
            attributes.addLink(url: url)
        }
        linkURL = ""
        showLinkField = false
    }
}

/// Every input that changes the Zen card document.
struct ZenDocumentKey: Equatable, Sendable {
    let threadID: MailThread.ID
    let bodyHTML: String
    let remoteImages: Bool
    let darkMode: Bool
}

/// The Zen card document, built once per `ZenDocumentKey` away from `body`.
struct ZenRenderedDocument: Equatable, Sendable {
    let key: ZenDocumentKey
    let document: EmailHTMLDocument.RenderedDocument

    static func needsRender(_ current: ZenRenderedDocument?, for key: ZenDocumentKey) -> Bool {
        current?.key != key
    }

    /// Builds the document off the main actor; the HTML/CSS assembly and
    /// entry-path hashing scale with the body size.
    static func render(_ key: ZenDocumentKey) async -> ZenRenderedDocument {
        await Task.detached(priority: .userInitiated) {
            ZenRenderedDocument(
                key: key,
                document: EmailHTMLDocument.makeRendered(
                    bodyHTML: key.bodyHTML,
                    remoteImages: key.remoteImages,
                    darkMode: key.darkMode
                )
            )
        }.value
    }

    /// A stale document stays mounted (the pooled web view keeps its page),
    /// but another thread's body is never shown under this thread's subject.
    func isPresentable(for threadID: MailThread.ID) -> Bool {
        key.threadID == threadID
    }
}

/// Full-screen distraction-free triage: animated
/// countdown counter, one email card at a time, keyboard-first action bar,
/// and an Inbox Zero celebration with session stats.
struct ZenModeView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.decorativeMotionAllowed) private var allowsDecorativeMotion
    @State private var bodyHeight: CGFloat = 400
    @State private var renderedDocument: ZenRenderedDocument?

    private var rendersEmailDark: Bool {
        ui.rendersEmailDark(systemColorScheme: colorScheme)
    }

    private func documentKey(for thread: MailThread) -> ZenDocumentKey {
        ZenDocumentKey(
            threadID: thread.id,
            bodyHTML: store.zenBodyHTML,
            remoteImages: ui.loadRemoteImages,
            darkMode: rendersEmailDark
        )
    }

    var body: some View {
        ZStack {
            ZenPalette.bgPrimary.ignoresSafeArea()

            if store.isTutorialCelebrating {
                tutorialCelebration
            } else if store.isZenEmpty {
                emptyState
            } else if store.isZenCelebrating {
                celebration
            } else if let thread = store.selectedThread {
                VStack(spacing: 0) {
                    counter

                    VStack(alignment: .leading, spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                Color.clear
                                    .frame(height: 0)
                                    .id(thread.id)
                                messageHeader(thread)
                                if let renderedDocument {
                                    EmailBodyWebView(
                                        document: renderedDocument.document,
                                        contentHeight: $bodyHeight,
                                        surface: .zen,
                                        presentationID: renderedDocument.key.threadID
                                    )
                                    .frame(height: max(bodyHeight, 120))
                                    .opacity(renderedDocument.isPresentable(for: thread.id) ? 1 : 0)
                                }
                            }
                            .onChange(of: store.selectedThreadID, initial: true) { _, id in
                                guard id == thread.id else { return }
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    proxy.scrollTo(thread.id, anchor: .top)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    ZenActionBar(
                        store: store,
                        onSnooze: { ui.showSnoozePicker = true },
                        onReply: { mode in
                            ui.closeOverlay()
                            store.openSelectedThread()
                            store.showReplyCard(mode: mode)
                        },
                        onForward: {
                            if store.beginForward() {
                                ui.overlay = .compose
                            }
                        }
                    )
                }
                .frame(maxWidth: ZenActionBarLayout.columnWidth)
                .padding(.top, 40)
                .padding(.horizontal, 24)
                .padding(.bottom, 22)
                .task(id: store.selectedThreadID) {
                    bodyHeight = 400
                    await store.loadZenMessages()
                }
                .task(id: documentKey(for: thread)) {
                    let key = documentKey(for: thread)
                    guard ZenRenderedDocument.needsRender(renderedDocument, for: key) else { return }
                    let rendered = await ZenRenderedDocument.render(key)
                    guard !Task.isCancelled else { return }
                    renderedDocument = rendered
                }
            }
        }
    }

    private func messageHeader(_ thread: MailThread) -> some View {
        let latest = store.zenMessage
        let sender = latest?.senderName ?? thread.sender
        let email = latest?.senderEmail ?? thread.senderEmail
        return VStack(alignment: .leading, spacing: 21) {
            Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                .font(.system(size: 26, weight: .semibold)).tracking(-0.45)
                .foregroundStyle(ZenPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 11) {
                SenderAvatar(sender: sender, email: email, avatarText: String(sender.prefix(1)), size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(sender).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ZenPalette.textPrimary)
                    Text(email).zenTypography(12).foregroundStyle(ZenPalette.textMuted)
                }.lineLimit(1)
                Spacer()
                if thread.messageCount > 1 {
                    Button {
                        ui.closeOverlay()
                        store.openSelectedThread()
                    } label: {
                        Label("\(thread.messageCount)", systemImage: "bubble.left.and.bubble.right")
                            .padding(.horizontal, 7).frame(height: 25)
                            .background(ZenPalette.bgSecondary, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(ZenButtonStyle(.row))
                    .accessibilityLabel("Open all \(thread.messageCount) messages")
                    .help("Open full conversation")
                }
                Text(thread.rowDateLabel).help(thread.fullDateLabel)
                Button {
                    _ = store.toggleStarred(threadID: thread.id)
                } label: {
                    Image(systemName: thread.isStarred ? "star.fill" : "star")
                        .font(.system(size: 15)).frame(width: 27, height: 27)
                        .foregroundStyle(thread.isStarred ? ZenPalette.starred : ZenPalette.textMuted)
                }
                .buttonStyle(ZenButtonStyle(.icon))
                .accessibilityLabel(thread.isStarred ? "Unstar" : "Star")
            }
            .font(.system(size: 12)).foregroundStyle(ZenPalette.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13).padding(.top, 24).padding(.bottom, 14)
    }

    private var counter: some View {
        let left = store.threads.count
        let total = max(1, left + store.zenActioned)
        return HStack(spacing: 12) {
            Label("Zen Mode", systemImage: "circle.lefthalf.filled")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            ProgressView(value: Double(store.zenActioned), total: Double(total))
                .progressViewStyle(.linear).tint(ZenPalette.textSecondary)
                .frame(width: 108).accessibilityLabel("Mail triaged")
            Text("\(left) left").monospacedDigit()
                .contentTransition(allowsDecorativeMotion ? .numericText(countsDown: true) : .identity)
            Divider().frame(height: 15)
            Button { ui.closeOverlay() } label: {
                HStack(spacing: 7) {
                    Text("Exit")
                    Text("esc").font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 5).frame(height: 18)
                        .background(ZenPalette.bgActive, in: RoundedRectangle(cornerRadius: 4))
                }.frame(height: 28)
            }
            .buttonStyle(ZenButtonStyle(.row))
            .accessibilityLabel("Exit Zen Mode")
        }
        .font(.system(size: 13)).foregroundStyle(ZenPalette.textMuted)
        .padding(.horizontal, 12).padding(.bottom, 13)
        .overlay(alignment: .bottom) { Divider() }
        .animation(allowsDecorativeMotion ? ZenAnim.settle : nil, value: left)
    }

    /// Shown when Zen was entered with nothing to triage; exits on its own.
    private var emptyState: some View {
        VStack(spacing: 12) {
            InboxZeroMark(celebrate: false)
            Text("Nothing to triage")
                .zenTypography(16)
                .foregroundStyle(ZenPalette.textMuted)
        }
        .task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  ui.overlay == .zen,
                  store.isZenEmpty
            else { return }
            ui.closeOverlay()
        }
    }

    private var celebration: some View {
        VStack(spacing: 12) {
            InboxZeroMark(celebrate: true)
            Text("Inbox Zero")
                .zenTypography(34, .bold)
                .foregroundStyle(ZenPalette.textPrimary)
            Text("\(store.zenActioned) email\(store.zenActioned == 1 ? "" : "s") triaged in \(elapsedString)")
                .zenTypography(14)
                .foregroundStyle(ZenPalette.textMuted)
        }
        .task {
            do {
                try await Task.sleep(for: .seconds(3.5))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  ui.overlay == .zen,
                  store.isZenCelebrating
            else { return }
            ui.closeOverlay()
        }
    }

    private var elapsedString: String {
        let elapsed = max(0, Int(Date().timeIntervalSince(store.zenStartedAt).rounded()))
        let minutes = elapsed / 60
        let seconds = elapsed % 60
        return minutes > 0 ? "\(minutes)m \(String(format: "%02d", seconds))s" : "\(seconds)s"
    }

    /// Calm tutorial handoff. No auto-exit — Esc is the documented dismissal
    /// and is routed by TutorialKeyRouter to finishTutorial.
    private var tutorialCelebration: some View {
        VStack(spacing: 0) {
            Image(systemName: "checkmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(OnboardingVisualStyle.ink)
                .frame(width: 48, height: 48)
                .background(Color.white.opacity(0.92), in: Circle())
                .padding(.top, 36)

            Text("You know the flow.")
                .zenTypography(34, .semibold)
                .tracking(-0.75)
                .foregroundStyle(OnboardingVisualStyle.inkText)
                .padding(.top, 20)

            Text("You finished the tutorial.")
                .zenTypography(13)
                .foregroundStyle(OnboardingVisualStyle.inkSecondary)
                .padding(.top, 10)

            OnboardingKeycap(text: "Esc", compact: true)
                .padding(.top, 22)

            Text("Press Esc to continue.")
                .zenTypography(10.5)
                .foregroundStyle(OnboardingVisualStyle.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
        }
        .padding(34)
        .frame(maxWidth: 540)
        .background(OnboardingVisualStyle.ink, in: RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .stroke(OnboardingVisualStyle.inkHairline, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.24), radius: 30, y: 14)
        .padding(30)
    }
}

enum ZenActionBarLayout {
    static let columnWidth: CGFloat = 760
    static let spacing: CGFloat = 3
    static let buttonHorizontalPadding: CGFloat = 9
    static let separatorWidth: CGFloat = 7
    static let primary: [(key: String, label: String)] = [
        ("E", "Archive"), ("H", "Snooze"), ("↵", "Reply All"),
        ("R", "Reply"), ("F", "Forward"), ("U", "Unread"),
    ]
    static let trailing: (key: String, label: String) = ("Space", "Skip")
}

/// Bottom action bar mirroring the Zen keyboard shortcuts as clickable buttons.
/// Each press flashes its button for 150 ms.
private struct ZenActionBar: View {
    @Bindable var store: MailStore
    let onSnooze: () -> Void
    let onReply: (ReplyMode) -> Void
    let onForward: () -> Void
    @State private var flashKey: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false)
            controls(compact: true)
        }
        .padding(6)
        .background(ZenPalette.bgSecondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(ZenPalette.border, lineWidth: 0.75) }
        .padding(.top, 12)
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: ZenActionBarLayout.spacing) {
            ForEach(ZenActionBarLayout.primary, id: \.key) { item in
                action(item.key, item.label, compact: compact)
            }
            Divider().frame(width: ZenActionBarLayout.separatorWidth, height: 18)
            let skip = ZenActionBarLayout.trailing
            action(skip.key, skip.label, compact: compact)
        }
        .fixedSize()
    }

    private func perform(_ key: String) {
        switch key {
        case "E": store.zenArchive()
        case "H": onSnooze()
        case "↵": onReply(.replyAll)
        case "R": onReply(.reply)
        case "F": onForward()
        case "U": store.zenMarkUnreadAndSkip()
        case "Space": store.zenSkipNext()
        default: break
        }
    }

    private func action(_ key: String, _ label: String, compact: Bool) -> some View {
        ZenActionButton(key: key, label: label, compact: compact, isFlashing: flashKey == key) {
            flashKey = key
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if flashKey == key { flashKey = nil }
            }
            perform(key)
        }
    }
}

struct ZenActionButton: View {
    let key: String
    let label: String
    var compact = false
    let isFlashing: Bool
    let action: () -> Void
    @Environment(\.decorativeMotionAllowed) private var motionAllowed

    var body: some View {
        Button(action: action) {
            let primary = key == "E"
            HStack(spacing: 7) {
                if !compact || primary || key == "Space" {
                    Text(label).font(.system(size: 12.5, weight: .medium))
                }
                Text(key).font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
                    .background((primary ? ZenPalette.bgPrimary : ZenPalette.textPrimary).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 5))
            }
            .fixedSize().padding(.horizontal, compact ? 6 : ZenActionBarLayout.buttonHorizontalPadding).frame(height: 33)
            .foregroundStyle(primary ? ZenPalette.bgPrimary : ZenPalette.textSecondary)
            .background(primary ? ZenPalette.textPrimary : (isFlashing ? ZenPalette.bgActive : .clear),
                        in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.row))
        .help("\(label) (\(key))").accessibilityLabel(label)
        .animation(motionAllowed && !isFlashing ? ZenAnim.release : nil, value: isFlashing)
    }
}
