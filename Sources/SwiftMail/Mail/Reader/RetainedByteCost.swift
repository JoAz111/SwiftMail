// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

/// Conservative byte estimates for reconstructible mail caches.
///
/// Swift does not expose an object's complete heap footprint. These estimates
/// count every variable-sized payload retained by the cache and a fixed value
/// overhead, which is sufficient for deterministic eviction without repeatedly
/// walking large message bodies on the main actor.
enum RetainedByteCost {
    private static let valueOverhead = 64

    static func readingPane(_ snapshot: ReadingPaneSnapshot) -> Int {
        snapshot.messages.reduce(0) { $0 + message($1) }
            + snapshot.attachmentsByMessageID.reduce(0) { total, pair in
                total + string(pair.key) + pair.value.reduce(0) { $0 + attachment($1) }
            }
    }

    static func renderedDocument(_ document: EmailHTMLDocument.RenderedDocument) -> Int {
        var total = valueOverhead
        total += string(document.parentHTML)
        total += document.frameDocuments.reduce(0) {
            $0 + string($1.key) + string($1.value)
        }
        total += document.deferredFrameDocuments.reduce(0) { total, pair in
            total + string(pair.key) + frameInput(pair.value)
        }
        total += document.inlineImageResources.reduce(0) { total, pair in
            total + string(pair.key) + inlineResource(pair.value)
        }
        total += string(document.entryPath)
        total += optionalString(document.threadID)
        total += document.messageIDs.reduce(0) { $0 + string($1) }
        if let update = document.hostUpdate {
            total += valueOverhead
                + string(update.bodyHTML)
                + string(update.css)
        }
        total += document.encodedDocuments.reduce(0) {
            $0 + string($1.key) + $1.value.count
        }
        return total
    }

    private static func message(_ message: MailMessage) -> Int {
        var total = valueOverhead
            + string(message.id)
            + string(message.threadID)
            + optionalString(message.senderName)
            + optionalString(message.senderEmail)
            + string(message.subject)
            + string(message.bodyHTML)
            + optionalString(message.bodyText)
            + optionalString(message.rfcMessageID)
            + optionalString(message.inReplyTo)
            + optionalString(message.gmailMessageID)
            + optionalString(message.summaryText)
        total += message.references.reduce(0) { $0 + string($1) }
        total += message.recipients.reduce(0) {
            $0 + valueOverhead
                + optionalString($1.name)
                + string($1.email)
                + string($1.kind)
        }
        if let invite = message.calendarInvite {
            total += calendarInvite(invite)
        }
        return total
    }

    private static func attachment(_ attachment: MessageAttachment) -> Int {
        valueOverhead
            + string(attachment.id)
            + string(attachment.messageID)
            + string(attachment.filename)
            + string(attachment.mimeType)
            + optionalString(attachment.contentID)
    }

    private static func calendarInvite(_ invite: ICSInvite) -> Int {
        var total = valueOverhead
            + string(invite.uid)
            + string(invite.summary)
            + optionalString(invite.location)
            + optionalString(invite.details)
            + string(invite.timeZoneIdentifier)
            + invite.sourceData.count
        if let organizer = invite.organizer {
            total += participant(organizer)
        }
        total += invite.attendees.reduce(0) { $0 + participant($1) }
        return total
    }

    private static func participant(_ participant: ICSParticipant) -> Int {
        valueOverhead
            + optionalString(participant.name)
            + string(participant.email)
    }

    private static func frameInput(_ input: EmailHTMLDocument.FrameDocumentInput) -> Int {
        valueOverhead
            + string(input.bodyHTML)
            + input.cidURLs.reduce(0) {
                $0 + string($1.key) + string($1.value)
            }
    }

    private static func inlineResource(_ resource: EmailInlineImageResource) -> Int {
        valueOverhead
            + string(resource.accountID)
            + string(resource.messageID)
            + string(resource.attachmentID)
            + string(resource.mimeType)
    }

    private static func optionalString(_ value: String?) -> Int {
        value.map(string) ?? 0
    }

    private static func string(_ value: String) -> Int {
        value.utf8.count
    }
}
