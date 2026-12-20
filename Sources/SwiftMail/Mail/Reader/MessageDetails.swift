// SPDX-License-Identifier: MIT

import MailFormats
import SwiftUI
import AppKit

/// Owns high-frequency ResizeObserver updates so WebKit height changes
/// invalidate only the body slot, not the full reading-pane hierarchy.
struct ReadingPaneEmailBody: View {
    let document: EmailHTMLDocument.RenderedDocument?
    let presentationID: String
    var surface: WebKitWarmer.Surface = .reading
    let onMessageAction: (WebKitWarmer.MessageAction) -> Void
    var inlineReplyPresentation: WebKitWarmer.InlineReplyPresentation = .empty
    var onInlineReplyAnchor: (WebKitWarmer.InlineReplyAnchor?) -> Void = { _ in }
    var onPresented: (() -> Void)?
    @State private var bodyHeight: CGFloat = 120

    var body: some View {
        // Stays mounted while the next thread's document is built (`nil`):
        // the web view is masked and the previous height is kept until the
        // new document measures, so a thread switch neither re-hosts WebKit
        // nor collapses the body to its minimum.
        EmailBodyWebView(
            document: document,
            contentHeight: $bodyHeight,
            surface: surface,
            presentationID: presentationID,
            onMessageAction: onMessageAction,
            inlineReplyPresentation: inlineReplyPresentation,
            onInlineReplyAnchor: onInlineReplyAnchor,
            onPresented: onPresented
        )
        .frame(height: max(bodyHeight, 120))
        .onChange(of: presentationID, initial: true) {
            onInlineReplyAnchor(nil)
        }
    }
}

struct ReplyQuoteHTMLView: View {
    let document: EmailHTMLDocument.RenderedDocument
    let presentationID: String

    var body: some View {
        ReadingPaneEmailBody(
            document: document,
            presentationID: presentationID,
            surface: .replyQuote,
            onMessageAction: { _ in }
        )
    }
}

struct FollowUpChip: View {
    var body: some View {
        Label("Follow Up", systemImage: "bell.badge")
            .mailTypography(11, .medium)
            .foregroundStyle(AppPalette.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(AppPalette.bgHover, in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MailSummaryText: View {
    let summary: String?
    let errorMessage: String?

    @ViewBuilder
    var body: some View {
        if let summary {
            Text(summary)
                .mailTypography(14)
                .foregroundStyle(AppPalette.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let errorMessage {
            Text(errorMessage)
                .mailTypography(13)
                .foregroundStyle(AppPalette.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ThreadLabelChips: View {
    let labels: [GmailLabel]
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        HStack(spacing: 5) {
            ForEach(labels.prefix(3)) { label in
                let colors = colors(for: label)
                Text(label.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(colors.background.mix(with: colorScheme == .dark ? .white : .black, by: 0.42))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(colors.background.opacity(colorScheme == .dark ? 0.17 : 0.13),
                                in: RoundedRectangle(cornerRadius: 5))
                    .help(label.name)
            }
            if labels.count > 3 {
                Text("+\(labels.count - 3)").font(.caption).foregroundStyle(AppPalette.textMuted)
            }
        }
        .lineLimit(1)
    }

    private func colors(for label: GmailLabel) -> LabelColorPresentation.Colors {
        LabelColorPresentation.colors(
            for: label.colorHex,
            seed: label.name,
            colorScheme: colorScheme
        )
    }
}

struct CalendarInviteCard: View {
    let invite: ICSInvite
    let response: ICSRSVPResponse?
    let onRespond: (ICSRSVPResponse) -> Void
    @State private var handoffError: String?

    var presentation: ICSInvitePresentation { ICSInvitePresentation(invite: invite) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: invite.method == .cancel ? "calendar.badge.exclamationmark" : "calendar")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(AppPalette.textSecondary)
                Text(presentation.title)
                    .mailTypography(15, .semibold)
                    .foregroundStyle(AppPalette.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let status = presentation.statusText {
                    Text(status)
                        .mailTypography(11, .semibold)
                        .foregroundStyle(AppPalette.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                inviteDetail("clock", text: dateText)
                if let location = presentation.locationText {
                    inviteDetail("mappin.and.ellipse", text: location)
                }
                if let organizer = presentation.organizerText {
                    inviteDetail("person", text: organizer)
                }
                if let details = presentation.detailsText {
                    inviteDetail("text.alignleft", text: details, lineLimit: 4)
                }
            }

            HStack(spacing: 8) {
                if invite.method == .request, invite.organizer != nil {
                    if let response {
                        Text(responseLabel(response))
                            .mailTypography(12, .medium)
                            .foregroundStyle(AppPalette.textSecondary)
                    } else {
                        responseButton("Accept", response: .accepted)
                        responseButton("Maybe", response: .tentative)
                        responseButton("Decline", response: .declined)
                    }
                }
                Spacer(minLength: 8)
                Button("Add to Calendar") { openInCalendar() }
                    .buttonStyle(.bordered)
                    .mailTypography(12, .medium)
            }

            if let handoffError {
                Text(handoffError)
                    .mailTypography(11)
                    .foregroundStyle(AppPalette.textMuted)
            }
        }
        .padding(16)
        .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(AppPalette.border) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar invitation: \(presentation.title)")
    }

    private var dateText: String {
        presentation.startText == presentation.endText
            ? presentation.startText
            : "\(presentation.startText) – \(presentation.endText)"
    }

    private func inviteDetail(_ symbol: String, text: String, lineLimit: Int = 2) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 14)
                .foregroundStyle(AppPalette.textMuted)
            Text(text)
                .mailTypography(12.5)
                .foregroundStyle(AppPalette.textSecondary)
                .lineLimit(lineLimit)
        }
    }

    private func responseButton(_ label: String, response: ICSRSVPResponse) -> some View {
        Button(label) { onRespond(response) }
            .buttonStyle(.bordered)
            .mailTypography(12, .medium)
    }

    private func responseLabel(_ response: ICSRSVPResponse) -> String {
        switch response {
        case .accepted: "Accepted"
        case .tentative: "Maybe"
        case .declined: "Declined"
        }
    }

    private func openInCalendar() {
        do {
            let url = try CalendarInviteFileWriter().write(invite)
            guard NSWorkspace.shared.open(url) else {
                handoffError = "Calendar could not open this invitation."
                return
            }
            handoffError = nil
        } catch {
            handoffError = "Calendar could not open this invitation."
        }
    }
}
