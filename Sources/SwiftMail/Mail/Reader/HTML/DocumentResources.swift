// SPDX-License-Identifier: MIT

import MailFormats
import CryptoKit
import Foundation

extension EmailHTMLDocument {
    static func inlineResourcesFingerprint(
        _ inlineImageResources: [String: [String: EmailInlineImageResource]]
    ) -> String {
        inlineImageResources.keys.sorted().map { messageID in
            let images = inlineImageResources[messageID] ?? [:]
            let entries = images.keys.sorted().compactMap { contentID -> String? in
                guard let resource = images[contentID] else { return nil }
                return [
                    contentID, resource.accountID, resource.messageID,
                    resource.attachmentID, resource.mimeType, String(resource.sizeBytes),
                ].joined(separator: "=")
            }
            return messageID + "|" + entries.joined(separator: ",")
        }.joined(separator: ";")
    }

    static func attachmentFingerprint(
        _ attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]]
    ) -> String {
        attachmentsByMessageID.keys.sorted().map { messageID in
            let attachments = attachmentsByMessageID[messageID, default: []]
                .filter { !$0.inline }
                .sorted {
                    if $0.id == $1.id { return $0.filename < $1.filename }
                    return $0.id < $1.id
                }
                .map {
                    [
                        $0.id, $0.filename, $0.mimeType, String($0.sizeBytes),
                    ].joined(separator: "=")
                }
            return messageID + "|" + attachments.joined(separator: ",")
        }.joined(separator: ";")
    }

    static func normalizedResources(
        _ resources: [String: EmailInlineImageResource]
    ) -> [String: EmailInlineImageResource] {
        var normalized: [String: EmailInlineImageResource] = [:]
        for contentID in resources.keys.sorted() {
            guard let key = MailContentID.normalizedIdentifier(contentID),
                  normalized[key] == nil,
                  let resource = resources[contentID]
            else { continue }
            normalized[key] = resource
        }
        return normalized
    }

    static func messageFingerprint(_ messages: [MailMessage]) -> String {
        messages.map { message in
            let recipients = message.recipients.map { recipient in
                [recipient.name ?? "", recipient.email, recipient.kind].joined(separator: "\u{1f}")
            }.joined(separator: "\u{1e}")
            return [
                message.id,
                message.threadID,
                message.senderName ?? "",
                message.senderEmail ?? "",
                message.subject,
                String(message.timestamp),
                message.bodyHTML,
                message.bodyText ?? "",
                recipients,
            ].joined(separator: "\u{1d}")
        }.joined(separator: "\u{1c}")
    }

    static func stringMapFingerprint(_ values: [String: String]) -> String {
        values.keys.sorted().map { key in
            "\(key)\u{1f}\(values[key] ?? "")"
        }.joined(separator: "\u{1e}")
    }

    static func renderedEntryPath(seed: String) -> String {
        let digest = SHA256.hash(data: Data(seed.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func threadDocumentPath(entryPath: String) -> String {
        "/thread/\(entryPath)"
    }

    static func frameDocumentPath(entryPath: String, frameID: String) -> String {
        "/message/\(entryPath)/\(frameID)"
    }

    static func inlineImageResourcePath(
        entryPath: String,
        frameID: String,
        resourceID: String
    ) -> String {
        "/resource/\(entryPath)/\(frameID)/\(resourceID)"
    }

    static func renderURL(path: String) -> URL {
        var components = URLComponents()
        components.scheme = renderingScheme
        components.host = "email"
        components.path = path
        return components.url!
    }
}
