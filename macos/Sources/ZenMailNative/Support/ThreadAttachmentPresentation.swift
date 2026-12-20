// SPDX-License-Identifier: MIT
//
// This file provides shared Thread Attachment Presentation helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation
import UniformTypeIdentifiers

/// Keeps a long conversation's attachment history useful without letting it
/// displace the messages the user opened the thread to read.
enum ThreadAttachmentPresentation {
    static let collapsedLimit = 8

    static func visible(
        _ attachments: [MessageAttachment],
        expanded: Bool
    ) -> [MessageAttachment] {
        expanded ? attachments : Array(attachments.prefix(collapsedLimit))
    }

    static func hiddenCount(
        _ attachments: [MessageAttachment],
        expanded: Bool
    ) -> Int {
        max(0, attachments.count - visible(attachments, expanded: expanded).count)
    }

    /// Gmail sometimes reports a generic MIME type even when the filename is
    /// specific. Prefer a meaningful MIME type, then fall back to the filename
    /// so macOS can present the familiar app/file icon without reading bytes.
    static func contentType(for attachment: MessageAttachment) -> UTType {
        contentType(mimeType: attachment.mimeType, filename: attachment.filename)
    }

    private static func contentType(mimeType rawMIMEType: String, filename: String) -> UTType {
        let mimeType = rawMIMEType
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let typeFromMIME = mimeType.isEmpty ? nil : UTType(mimeType: mimeType)
        if let typeFromMIME, typeFromMIME != .data {
            return typeFromMIME
        }

        let filenameExtension = (filename as NSString)
            .pathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !filenameExtension.isEmpty,
           let typeFromExtension = UTType(filenameExtension: filenameExtension) {
            return typeFromExtension
        }

        return typeFromMIME ?? .data
    }
}
