// SPDX-License-Identifier: MIT

// Defines the visual and editing controls shared by full-screen compose and inline
// reply. Message validation, drafts, and sending remain in the owning compose views
// and stores; this file standardizes editor setup, recipient entry, and toolbar chrome.

import AppKit
import SwiftUI
import InfomaniakRichHTMLEditor

/// Rich-text chrome shared by the fullscreen compose modal and the inline
/// reply card, so the two always share one look and feel: the same themed
/// body editor, the same formatting toolbar, and the same dark Send button.
enum ComposeChrome {
    static let editorSpellCheckEnabled = true
    static let editorAutoCorrectEnabled = true

    /// macOS 27 can abort if WebKit presents its remote completion list while
    /// AppKit is ordering an autocorrection subpanel. Inline predictions are a
    /// separate WebKit feature, so suppress that panel while preserving normal
    /// spelling checks and automatic replacements.
    static let editorInputPolicyScript = """
    const editor = document.getElementById('swift-rich-html-editor');
    if (editor) {
      editor.setAttribute('writingsuggestions', 'false');
      editor.setAttribute('autocorrect', 'on');
      editor.setAttribute('spellcheck', 'true');
    }
    """

    @MainActor
    static func applyEditorInputPolicy(to editorView: RichHTMLEditorView) {
        editorView.spellCheckEnabled = editorSpellCheckEnabled
        editorView.autoCorrectEnabled = editorAutoCorrectEnabled
        editorView.webView.evaluateJavaScript(editorInputPolicyScript)
    }

    /// The shared editor stays mounted while compose is hidden so it can reopen
    /// without a WebKit cold start. During an asynchronous WebKit relayout the
    /// inner surface can briefly retain its previous frame; AppKit views do not
    /// clip subviews by default, so those stale pixels can otherwise paint over
    /// the Subject divider. Keep both native surfaces inside the SwiftUI slot.
    @MainActor
    static func containEditorSurface(_ editorSurface: NSView, webSurface: NSView) {
        editorSurface.clipsToBounds = true
        webSurface.clipsToBounds = true
    }

    /// Opacity 0 keeps the mounted compose editor warm but leaves its
    /// WKWebView visible to WebKit, so the page keeps running timers, animation
    /// frames, and painting. Hiding the view lets WebKit throttle it. A focused
    /// editor resigns first: AppKit would otherwise hand focus to the hidden
    /// view's next key view, which can sit in the mail surface.
    @MainActor
    static func applyEditorVisibility(to editorView: RichHTMLEditorView?, composeOpen: Bool) {
        guard let webView = editorView?.webView else { return }
        let hidden = !composeOpen
        guard webView.isHidden != hidden else { return }
        if hidden,
           let window = webView.window,
           ComposeEditorFocus.ownsFirstResponder(window.firstResponder, inside: webView) {
            window.makeFirstResponder(nil)
        }
        webView.isHidden = hidden
    }

    /// Adaptive theme injected into the editor's document so the
    /// contenteditable follows the app's appearance.
    static let editorCSS = """
    :root { color-scheme: light dark; }
    html, body { height: 100%; margin: 0; padding: 0; background: transparent; }
    #swift-rich-html-editor { min-height: 100%; box-sizing: border-box; outline: none; \
    padding-top: 2px; scroll-padding-top: 2px; \
    color: #1c1c1e; caret-color: #1c1c1e; \
    font-family: -apple-system, system-ui, "SF Pro Text", sans-serif; \
    font-size: 14px; line-height: 1.55; }
    @media (prefers-color-scheme: dark) { #swift-rich-html-editor { color: #f2f2f7; caret-color: #f2f2f7; } }
    a { color: #2563eb; }
    @media (prefers-color-scheme: dark) { a { color: #6ea0ff; } }
    ::selection { background: rgba(127,127,127,0.28); }
    """

    /// Normalize a user-typed link into a URL, defaulting to https.
    static func normalizedURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        return URL(string: normalized)
    }

    static func adaptiveEditorHeight(for availableHeight: CGFloat) -> CGFloat {
        max(150, availableHeight - 298)
    }

    /// Leave a blank line above any forwarded content and the sender’s signature.
    static func composeInitialContent(
        bodyHTML: String = "",
        signatureHTML: String
    ) -> String {
        var content = "<p><br></p>"
        if !bodyHTML.isEmpty { content += bodyHTML }
        content += signatureFooter(signatureHTML: signatureHTML)
        return content
    }

    /// The exact editor suffix injected for the selected From identity. Views
    /// retain this snapshot so an identity change never overwrites text the
    /// user added inside the signature block.
    static func signatureFooter(signatureHTML: String) -> String {
        signatureHTML.isEmpty ? "" : "<div>-- </div>" + signatureHTML
    }

    static func replacingSignatureFooter(
        in currentHTML: String,
        injectedFooter: String?,
        replacementFooter: String
    ) -> String? {
        guard let injectedFooter else { return nil }
        guard !injectedFooter.isEmpty else { return currentHTML + replacementFooter }
        guard currentHTML.hasSuffix(injectedFooter) else { return nil }
        return String(currentHTML.dropLast(injectedFooter.count)) + replacementFooter
    }
}

/// Snapshot used to reject autocomplete results that finish after the user
/// has changed fields or continued typing. Backend cancellation is best effort,
/// so every result is also checked against the exact query that launched it.
struct RecipientAutocompleteRequest: Equatable, Sendable {
    let queryText: String
    let token: String

    init(text: String) {
        queryText = text
        token = RecipientParsing.activeToken(in: text)
    }

    func isCurrent(text: String, isFocused: Bool) -> Bool {
        isFocused && text == queryText && RecipientParsing.activeToken(in: text) == token
    }
}

/// Keeps the on-screen autocomplete list while the debounced lookup for a new
/// token is in flight, instead of blanking it on every keystroke. Mirrors the
/// contact index's case-insensitive CONTAINS over email or display name and
/// its two-character minimum.
enum RecipientSuggestionFilter {
    static func retained(_ suggestions: [Contact], matching token: String) -> [Contact] {
        let needle = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 2 else { return [] }
        return suggestions.filter {
            $0.email.lowercased().contains(needle)
                || ($0.name?.lowercased().contains(needle) ?? false)
        }
    }
}

/// Ends rich-editor input synchronously before an asynchronous send captures
/// the message. SwiftUI hit-testing does not revoke an AppKit first responder
/// that already owns keyboard focus, so this bridge is intentionally explicit.
@MainActor
enum ComposeEditorFocus {
    @discardableResult
    static func endEditing(_ view: NSView?) -> Bool {
        guard let window = view?.window else { return false }
        return window.makeFirstResponder(nil)
    }

    @discardableResult
    static func restoreEditing(_ view: NSView?) -> Bool {
        guard let view, let window = view.window else { return false }
        return window.makeFirstResponder(view)
    }

    static func ownsFirstResponder(_ responder: NSResponder?, inside view: NSView) -> Bool {
        guard var responderView = responder as? NSView else { return false }
        while true {
            if responderView === view { return true }
            guard let parent = responderView.superview else { return false }
            responderView = parent
        }
    }
}

/// Owns the imperative edge between a SwiftUI presentation and WebKit's
/// asynchronously loaded editable document. A focus request survives the
/// representable's cold load, but can never outlive the presentation that
/// requested it.
struct ComposeEditorFocusReadiness {
    private var hasRequest = false
    private var editorAttached = false
    private var editorLoaded = false
    private var windowIsKey = false

    private var shouldAttempt: Bool {
        hasRequest && editorAttached && editorLoaded && windowIsKey
    }

    mutating func requestFocus() -> Bool {
        hasRequest = true
        return shouldAttempt
    }

    mutating func attach(editorLoaded: Bool, windowIsKey: Bool) -> Bool {
        editorAttached = true
        self.editorLoaded = editorLoaded
        self.windowIsKey = windowIsKey
        return shouldAttempt
    }

    mutating func editorDidLoad(windowIsKey: Bool) -> Bool {
        editorLoaded = true
        self.windowIsKey = windowIsKey
        return shouldAttempt
    }

    mutating func windowDidBecomeKey() -> Bool {
        windowIsKey = true
        return shouldAttempt
    }

    mutating func updateWindow(isKey: Bool) -> Bool {
        windowIsKey = isKey
        return shouldAttempt
    }

    mutating func completeFocus() {
        hasRequest = false
    }

    mutating func cancel() {
        hasRequest = false
    }
}

@MainActor
final class ComposeEditorFocusCoordinator {
    private struct Request {
        let token: UInt64
        let script: String
        let isCurrent: @MainActor () -> Bool
    }

    private weak var editor: RichHTMLEditorView?
    private var readiness = ComposeEditorFocusReadiness()
    private var request: Request?
    private var nextToken: UInt64 = 0
    private var focusTask: Task<Void, Never>?
    private var keyWindowObserver: NSObjectProtocol?

    deinit {
        if let keyWindowObserver {
            NotificationCenter.default.removeObserver(keyWindowObserver)
        }
    }

    func attach(_ editor: RichHTMLEditorView) {
        self.editor = editor
        _ = readiness.attach(
            editorLoaded: editor.isEditorLoaded,
            windowIsKey: editor.window?.isKeyWindow == true
        )
        attemptFocusIfReady()
    }

    func editorDidLoad(_ editor: RichHTMLEditorView) {
        self.editor = editor
        _ = readiness.editorDidLoad(windowIsKey: editor.window?.isKeyWindow == true)
        attemptFocusIfReady()
    }

    func requestFocus(
        script: String,
        isCurrent: @escaping @MainActor () -> Bool
    ) {
        nextToken &+= 1
        request = Request(token: nextToken, script: script, isCurrent: isCurrent)
        _ = readiness.requestFocus()
        observeKeyWindow()
        attemptFocusIfReady()
    }

    private func observeKeyWindow() {
        guard keyWindowObserver == nil else { return }
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.editor?.window?.isKeyWindow == true
                else { return }
                _ = self.readiness.windowDidBecomeKey()
                self.attemptFocusIfReady()
            }
        }
    }

    private func attemptFocusIfReady() {
        guard let editor, let request else { return }
        let isReady = readiness.updateWindow(isKey: editor.window?.isKeyWindow == true)
        guard isReady else { return }

        focusTask?.cancel()
        focusTask = Task { @MainActor [weak self, weak editor] in
            for attempt in 0..<2 {
                if attempt == 1 {
                    try? await Task.sleep(for: .milliseconds(16))
                }
                guard !Task.isCancelled,
                      let self,
                      let editor,
                      self.request?.token == request.token,
                      request.isCurrent(),
                      editor.isEditorLoaded,
                      let window = editor.window,
                      window.isKeyWindow
                else { return }
                guard editor.webView.acceptsFirstResponder,
                      window.makeFirstResponder(editor.webView)
                else { continue }

                let focused = (try? await editor.webView.evaluateJavaScript(
                    request.script
                )) as? Bool
                guard focused == true,
                      ComposeEditorFocus.ownsFirstResponder(
                        window.firstResponder,
                        inside: editor.webView
                      )
                else { continue }
                guard !Task.isCancelled,
                      self.request?.token == request.token,
                      request.isCurrent()
                else { return }
                self.completeFocus(token: request.token)
                return
            }
        }
    }

    private func completeFocus(token: UInt64) {
        guard request?.token == token else { return }
        request = nil
        readiness.completeFocus()
        focusTask = nil
        removeKeyWindowObserver()
    }

    func cancel() {
        focusTask?.cancel()
        focusTask = nil
        request = nil
        readiness.cancel()
        removeKeyWindowObserver()
    }

    private func removeKeyWindowObserver() {
        guard let keyWindowObserver else { return }
        NotificationCenter.default.removeObserver(keyWindowObserver)
        self.keyWindowObserver = nil
    }
}

/// Compact From control shared by full compose and inline reply. Selection is
/// view-owned; the send service remains the authority that validates aliases.
struct FromIdentityPicker: View {
    let identities: [SendAsIdentity]
    let fallbackEmail: String?
    let selection: SendAsIdentity?
    let onSelect: (SendAsIdentity) -> Void

    private var selectedLabel: String {
        selection?.label ?? fallbackEmail ?? "Account default"
    }

    var body: some View {
        HStack(spacing: 12) {
            Text("From")
                .zenTypography(13, .medium)
                .foregroundStyle(ZenPalette.textSecondary)
                .frame(width: 46, alignment: .leading)
            if identities.count > 1 {
                Menu {
                    ForEach(identities) { identity in
                        Button {
                            onSelect(identity)
                        } label: {
                            HStack {
                                Text(identity.label)
                                if identity.id.caseInsensitiveCompare(selection?.id ?? "") == .orderedSame {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(selectedLabel)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textPrimary)
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("From")
                .accessibilityValue(selectedLabel)
            } else {
                Text(selectedLabel)
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .accessibilityLabel("From")
                    .accessibilityValue(selectedLabel)
            }
        }
        .frame(minHeight: 32)
    }
}

/// A single recipient field with inline contact autocomplete, shared by the
/// compose modal and the reply card so both read identically. Manages its own
/// focus and suggestion list; only the focused field shows suggestions.
struct RecipientInput: View {
    let placeholder: String
    @Binding var text: String
    let store: MailStore
    var trailing: AnyView? = nil

    @FocusState private var focused: Bool
    @State private var suggestions: [Contact] = []
    @State private var selectedSuggestionIndex = 0

    init(placeholder: String, text: Binding<String>, store: MailStore, trailing: AnyView? = nil) {
        self.placeholder = placeholder
        self._text = text
        self.store = store
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .frame(minHeight: 32)
                    .focused($focused)
                    .accessibilityLabel(placeholder)
                    .accessibilityIdentifier("compose.\(placeholder.lowercased())")
                    .task(id: "\(text)|\(focused)") {
                        guard focused else {
                            suggestions = []
                            return
                        }
                        let request = RecipientAutocompleteRequest(text: text)
                        suggestions = RecipientSuggestionFilter.retained(suggestions, matching: request.token)
                        if !suggestions.indices.contains(selectedSuggestionIndex) { selectedSuggestionIndex = 0 }
                        try? await Task.sleep(for: .milliseconds(150)) // debounce typing
                        guard !Task.isCancelled, request.isCurrent(text: text, isFocused: focused) else { return }
                        let matches = await store.contactSuggestions(for: request.token)
                        guard !Task.isCancelled, request.isCurrent(text: text, isFocused: focused) else { return }
                        suggestions = Array(matches.prefix(6))
                        selectedSuggestionIndex = 0
                    }
                    .onSubmit {
                        guard let contact = suggestions[safe: selectedSuggestionIndex] ?? suggestions.first else { return }
                        text = RecipientParsing.completing(text, with: contact.email)
                        suggestions = []
                        selectedSuggestionIndex = 0
                    }
                trailing
            }

        }
        .overlay(alignment: .topLeading) {
            if focused && !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, contact in
                        Button {
                            text = RecipientParsing.completing(text, with: contact.email)
                            suggestions = []
                            selectedSuggestionIndex = 0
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
                .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
                .offset(y: 32)
                .zIndex(1)
            }
        }
        .zIndex(focused ? 1 : 0)
    }
}

/// Rich HTML body editor, themed to the app and painted transparent so the
/// SwiftUI background shows through (no white load flash on macOS).
struct ComposeBodyEditor: View {
    @Binding var html: String
    @ObservedObject var attributes: TextAttributes
    var minHeight: CGFloat = 240
    var onEditorReady: ((RichHTMLEditorView) -> Void)? = nil
    var onEditorLoaded: ((RichHTMLEditorView) -> Void)? = nil

    var body: some View {
        RichHTMLEditor(
            html: $html,
            textAttributes: attributes,
            spellCheckEnabled: ComposeChrome.editorSpellCheckEnabled,
            autoCorrectEnabled: ComposeChrome.editorAutoCorrectEnabled
        )
            .editorCSS(ComposeChrome.editorCSS)
            .introspectEditor { editorView in
                // Make the inner WKWebView truly transparent so the dark
                // SwiftUI background shows through.
                editorView.webView.setValue(false, forKey: "drawsBackground")
                ComposeChrome.containEditorSurface(editorView, webSurface: editorView.webView)
                onEditorReady?(editorView)
            }
            .onEditorLoaded { editorView in
                ComposeChrome.containEditorSurface(editorView, webSurface: editorView.webView)
                ComposeChrome.applyEditorInputPolicy(to: editorView)
                onEditorReady?(editorView)
                onEditorLoaded?(editorView)
            }
            .frame(minHeight: minHeight)
            .clipped()
            .accessibilityLabel("Message body")
    }
}

/// Inline "https://…" entry, revealed by the toolbar's link button.
struct ComposeLinkField: View {
    @Binding var linkURL: String
    var onApply: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("https://…", text: $linkURL)
                .textFieldStyle(.plain)
                .zenTypography(13)
                .foregroundStyle(ZenPalette.textPrimary)
                .accessibilityLabel("Link URL")
                .onSubmit(onApply)
            Button("Add", action: onApply)
                .buttonStyle(ZenButtonStyle(.action))
                .zenTypography(12, .medium)
                .foregroundStyle(ZenPalette.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ZenPalette.bgHover, in: RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
    }
}

/// Formatting toolbar: bold / italic / underline / link / lists, then attach
/// and discard. Shared so compose and reply render an identical row.
struct ComposeFormatToolbar: View {
    @ObservedObject var attributes: TextAttributes
    @Binding var showLinkField: Bool
    var onDiscard: () -> Void
    var onAttach: () -> Void = {}
    let attachmentSurface: OutgoingAttachmentSurface
    var attachmentPickerDisabled = false

    var body: some View {
        HStack(spacing: 1) {
            fmtButton("bold", label: "Bold", active: attributes.hasBold) { attributes.bold() }
            fmtButton("italic", label: "Italic", active: attributes.hasItalic) { attributes.italic() }
            fmtButton("underline", label: "Underline", active: attributes.hasUnderline) { attributes.underline() }
            fmtButton("link", label: "Link", active: attributes.hasLink || showLinkField) { showLinkField.toggle() }
            fmtButton("list.bullet", label: "Bulleted list", active: attributes.hasUnorderedList) { attributes.unorderedList() }
            fmtButton("list.number", label: "Numbered list", active: attributes.hasOrderedList) { attributes.orderedList() }

            divider

            attachmentPickerButton

            divider

            iconButton("trash", label: "Discard draft", action: onDiscard)
        }
    }

    private var divider: some View {
        Rectangle().fill(ZenPalette.border).frame(width: 1, height: 16).padding(.horizontal, 6)
    }

    private var attachmentPickerButton: some View {
        let descriptor = OutgoingAttachmentAccessibility.picker(
            for: attachmentSurface,
            isEnabled: !attachmentPickerDisabled
        )
        return Button(action: onAttach) {
            Image(systemName: "paperclip")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(ZenPalette.textMuted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .disabled(attachmentPickerDisabled)
        .accessibilityLabel(Text(descriptor.label))
        .accessibilityHint(Text(descriptor.hint))
        .accessibilityValue(Text(descriptor.value))
        .accessibilityIdentifier(descriptor.identifier)
        .help(descriptor.help)
    }

    private func iconButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(ZenPalette.textMuted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .accessibilityLabel(label)
        .help(label)
    }

    private func fmtButton(_ systemImage: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(active ? ZenPalette.textPrimary : ZenPalette.textMuted)
                .frame(width: 28, height: 28)
                .background(active ? ZenPalette.bgActive : .clear, in: RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .accessibilityLabel(label)
        .accessibilityValue(active ? "On" : "Off")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
    }
}

/// High-contrast Send pill with the ⌘↩ hint, bound to Cmd-Return.
struct ComposeSendButton: View {
    var isSending: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(isSending ? "Sending…" : "Send")
                    .zenTypography(13, .medium)
                Text("⌘↩")
                    .zenTypography(11)
                    .opacity(0.6)
            }
            .foregroundStyle(ZenPalette.bgPrimary)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(ZenPalette.textPrimary, in: Capsule())
        }
        .buttonStyle(ZenButtonStyle(.action))
        .disabled(isSending)
        .keyboardShortcut(.return, modifiers: .command)
    }
}

struct OutgoingAttachmentChips: View {
    let attachments: [OutgoingAttachment]
    let surface: OutgoingAttachmentSurface
    let onRemove: (OutgoingAttachment) -> Void
    var removalDisabled = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    let chipDescriptor = OutgoingAttachmentAccessibility.chip(
                        for: attachment,
                        surface: surface
                    )
                    let removeDescriptor = OutgoingAttachmentAccessibility.remove(
                        for: attachment,
                        surface: surface,
                        isEnabled: !removalDisabled
                    )
                    HStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "paperclip")
                                .accessibilityHidden(true)
                            Text(chipDescriptor.visibleLabel)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(chipDescriptor.label))
                        .accessibilityHint(Text(chipDescriptor.hint))
                        .accessibilityValue(Text(chipDescriptor.value))
                        .accessibilityIdentifier(chipDescriptor.identifier)
                        .help(chipDescriptor.help)

                        Button {
                            onRemove(attachment)
                        } label: {
                            Image(systemName: "xmark")
                                .accessibilityHidden(true)
                        }
                        .buttonStyle(ZenButtonStyle(.icon))
                        .disabled(removalDisabled)
                        .accessibilityLabel(Text(removeDescriptor.label))
                        .accessibilityHint(Text(removeDescriptor.hint))
                        .accessibilityValue(Text(removeDescriptor.value))
                        .accessibilityIdentifier(removeDescriptor.identifier)
                        .help(removeDescriptor.help)
                    }
                    .zenTypography(11)
                    .foregroundStyle(ZenPalette.textMuted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(ZenPalette.bgHover, in: RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
                }
            }
        }
    }
}
