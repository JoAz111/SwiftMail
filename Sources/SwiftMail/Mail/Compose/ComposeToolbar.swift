// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import InfomaniakRichHTMLEditor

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
                .mailTypography(13)
                .foregroundStyle(AppPalette.textPrimary)
                .accessibilityLabel("Link URL")
                .onSubmit(onApply)
            Button("Add", action: onApply)
                .buttonStyle(MailButtonStyle(.action))
                .mailTypography(12, .medium)
                .foregroundStyle(AppPalette.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: LayoutMetrics.radiusSm))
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

    var divider: some View {
        Rectangle().fill(AppPalette.border).frame(width: 1, height: 16).padding(.horizontal, 6)
    }

    private var attachmentPickerButton: some View {
        let descriptor = OutgoingAttachmentAccessibility.picker(
            for: attachmentSurface,
            isEnabled: !attachmentPickerDisabled
        )
        return Button(action: onAttach) {
            Image(systemName: "paperclip")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(AppPalette.textMuted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(MailButtonStyle(.icon))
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
                .foregroundStyle(AppPalette.textMuted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(MailButtonStyle(.icon))
        .accessibilityLabel(label)
        .help(label)
    }

    private func fmtButton(_ systemImage: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(active ? AppPalette.textPrimary : AppPalette.textMuted)
                .frame(width: 28, height: 28)
                .background(active ? AppPalette.bgActive : .clear, in: RoundedRectangle(cornerRadius: LayoutMetrics.radiusSm))
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(MailButtonStyle(.icon))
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
                    .mailTypography(13, .medium)
                Text("⌘↩")
                    .mailTypography(11)
                    .opacity(0.6)
            }
            .foregroundStyle(AppPalette.bgPrimary)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(AppPalette.textPrimary, in: Capsule())
        }
        .buttonStyle(MailButtonStyle(.action))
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
                        .buttonStyle(MailButtonStyle(.icon))
                        .disabled(removalDisabled)
                        .accessibilityLabel(Text(removeDescriptor.label))
                        .accessibilityHint(Text(removeDescriptor.hint))
                        .accessibilityValue(Text(removeDescriptor.value))
                        .accessibilityIdentifier(removeDescriptor.identifier)
                        .help(removeDescriptor.help)
                    }
                    .mailTypography(11)
                    .foregroundStyle(AppPalette.textMuted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: LayoutMetrics.radiusSm))
                }
            }
        }
    }
}
