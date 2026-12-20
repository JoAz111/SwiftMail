// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ReplyCardView {
    @ViewBuilder
    var quotedMessageDisclosure: some View {
        if let context = replyContext, !context.quotedHTML.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        showQuotedMessage.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "ellipsis")
                        Text(showQuotedMessage ? "Hide quoted message" : "Show quoted message")
                    }
                    .mailTypography(11, .medium)
                    .foregroundStyle(AppPalette.textSecondary)
                }
                .buttonStyle(MailButtonStyle(.action))
                .accessibilityIdentifier("reply-quoted-message-toggle")

                if showQuotedMessage,
                   let input = replyQuoteRenderInput,
                   renderedReplyQuoteInput == input,
                   let renderedReplyQuote {
                    ReplyQuoteHTMLView(
                        document: renderedReplyQuote,
                        presentationID: [
                            input.targetMessageID ?? "quote",
                            renderedReplyQuote.entryPath,
                        ].joined(separator: ":")
                    )
                        .accessibilityIdentifier("reply-quoted-message-preview")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
    }

    var replyContext: ReplyContext? {
        store.replyContext(ownEmails: authenticatedFromIdentities.map(\.email))
    }

    var replyQuoteRenderInput: ReplyQuoteRenderInput? {
        guard let context = replyContext, !context.quotedHTML.isEmpty else { return nil }
        let inlineImageResources: [String: EmailInlineImageResource]
        if let targetMessageID = context.targetMessageID {
            inlineImageResources = store.openedInlineImageResources[targetMessageID] ?? [:]
        } else {
            inlineImageResources = [:]
        }
        return ReplyQuoteRenderInput(
            targetMessageID: context.targetMessageID,
            bodyHTML: context.quotedHTML,
            inlineImageResources: inlineImageResources,
            darkMode: darkMode
        )
    }

    func renderReplyQuoteDocument() async {
        guard let input = replyQuoteRenderInput else {
            renderedReplyQuote = nil
            renderedReplyQuoteInput = nil
            return
        }
        // ReplyBuilder's quote is already sanitized at the engine/persistence
        // boundary. Document construction only applies rendering policy and CID
        // resource URLs, and runs independently of reply visibility or focus.
        guard let document = await ReplyQuoteRenderWorker.render(operation: {
            EmailHTMLDocument.makeRenderedQuote(
                bodyHTML: input.bodyHTML,
                inlineImageResources: input.inlineImageResources,
                darkMode: input.darkMode
            )
        }) else { return }
        guard !Task.isCancelled, replyQuoteRenderInput == input else { return }
        renderedReplyQuote = document
        renderedReplyQuoteInput = input
    }

    var authenticatedFromIdentities: [SendAsIdentity] {
        SendAsIdentitySelection.authenticatedIdentities(
            gmailIdentities: settings.identities,
            accountEmail: store.activeAccountEmail
        )
    }

    var replyContextIdentity: String {
        guard let replyContext else { return "none" }
        return "\(replyContext.mode)|\(replyContext.targetMessageID ?? "latest")"
    }

    var replyRecipientSeed: ReplyRecipientSeed? {
        replyContext.map(ReplyRecipientSeed.init(context:))
    }

    var header: some View {
        HStack(spacing: 10) {
            Button {
                toggleRecipientDisclosure()
            } label: {
                replyHeaderLabel
            }
            .buttonStyle(MailButtonStyle(.row))
            .accessibilityValue(showRecipients ? "Expanded" : "Collapsed")
            .accessibilityHint(showRecipients ? "Hide recipient fields" : "Show To, Cc, and Bcc fields")
            Spacer()
            if !store.isTutorialMode {
                Button { store.hideReplyCard() } label: {
                    Image(systemName: "chevron.down").frame(width: 26, height: 26)
                }
                .buttonStyle(MailButtonStyle(.icon)).foregroundStyle(AppPalette.textMuted)
                .help("Collapse reply (Esc)").accessibilityLabel("Collapse reply")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 40)
    }

    private var replyHeaderLabel: some View {
        HStack(spacing: 7) {
            Image(systemName: store.replyMode == .replyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
                .foregroundStyle(AppPalette.textSecondary)
            Text(replyRecipientTitle).foregroundStyle(AppPalette.textPrimary)
            Image(systemName: showRecipients ? "chevron.up" : "chevron.down")
                .font(.system(size: 10)).foregroundStyle(AppPalette.textMuted)
        }
        .mailTypography(13, .semibold)
        .lineLimit(1)
    }

    private var replyRecipientTitle: String {
        let context = replyContext
        let toRecipients = RecipientParsing.parse(to)
        let ccRecipients = RecipientParsing.parse(cc)
        let bccRecipients = RecipientParsing.parse(bcc)
        return ReplyRecipientSummary.title(
            to: toRecipients.isEmpty ? context?.to ?? [] : toRecipients,
            cc: ccRecipients.isEmpty ? context?.cc ?? [] : ccRecipients,
            bcc: bccRecipients,
            displayNames: context?.recipientDisplayNames ?? [:]
        )
    }

    var recipientsVisible: Bool {
        showRecipients
    }

    private func toggleRecipientDisclosure() {
        showRecipients.toggle()
        if showRecipients {
            showCcBcc = !RecipientParsing.parse(cc).isEmpty
                || !RecipientParsing.parse(bcc).isEmpty
        } else {
            showCcBcc = false
        }
    }

    var recipients: some View {
        VStack(spacing: 4) {
            RecipientInput(placeholder: "To", text: $to, store: store, trailing: ccBccToggle)
            if showCcBcc {
                RecipientInput(placeholder: "Cc", text: $cc, store: store)
                RecipientInput(placeholder: "Bcc", text: $bcc, store: store)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private var ccBccToggle: AnyView? {
        guard !showCcBcc else { return nil }
        return AnyView(
            Button { showCcBcc = true } label: {
                HStack(spacing: 3) {
                    Text("Cc Bcc")
                        .mailTypography(12)
                        .foregroundStyle(AppPalette.textMuted)
                    Text("⌘⇧C")
                        .mailTypography(10)
                        .foregroundStyle(AppPalette.textMuted)
                        .opacity(0.7)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(MailButtonStyle(.action))
        )
    }

    var footer: some View {
        HStack(spacing: 0) {
            ComposeFormatToolbar(
                attributes: attributes,
                showLinkField: $showLinkField,
                onDiscard: discard,
                onAttach: chooseAttachments,
                attachmentSurface: .reply,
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

            ComposeSendButton(isSending: isSending, action: send)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}
