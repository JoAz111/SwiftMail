// SPDX-License-Identifier: MIT
//
// This file provides shared Outgoing Attachment Accessibility helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

enum OutgoingAttachmentSurface: String, Sendable {
    case compose
    case reply

    fileprivate var context: String {
        switch self {
        case .compose: "message"
        case .reply: "reply"
        }
    }
}

/// Text and identifiers shared by the visual attachment controls and assistive
/// technologies. Keeping these values pure makes the compose and reply
/// surfaces consistent without requiring UI tests to construct an AppKit panel.
struct OutgoingAttachmentControlDescriptor: Equatable, Sendable {
    let visibleLabel: String
    let label: String
    let hint: String
    let value: String
    let help: String
    let identifier: String
}

struct OutgoingAttachmentOpenPanelDescriptor: Equatable, Sendable {
    let title: String
    let prompt: String
    let message: String
}

enum OutgoingAttachmentAccessibility {
    static func picker(
        for surface: OutgoingAttachmentSurface,
        isEnabled: Bool
    ) -> OutgoingAttachmentControlDescriptor {
        descriptor(
            visibleLabel: "Add attachments",
            label: "Add attachments to \(surface.context)",
            hint: "Opens a file picker for one or more files.",
            value: availabilityValue(isEnabled),
            help: isEnabled
                ? "Choose one or more files to attach to this \(surface.context)."
                : "Attachments are unavailable while sending.",
            identifier: "\(surface.rawValue).attachments.picker"
        )
    }

    static func dropTarget(
        for surface: OutgoingAttachmentSurface,
        isEnabled: Bool
    ) -> OutgoingAttachmentControlDescriptor {
        let capitalizedContext = surface.context.prefix(1).uppercased() + surface.context.dropFirst()
        return descriptor(
            visibleLabel: "\(capitalizedContext) attachment drop target",
            label: "\(capitalizedContext) body and attachment drop target",
            hint: "Drop one or more files to attach them.",
            value: availabilityValue(isEnabled),
            help: isEnabled
                ? "Drop files here to attach them to this \(surface.context)."
                : "File drops are unavailable while sending.",
            identifier: "\(surface.rawValue).attachments.drop-target"
        )
    }

    static func chip(
        for attachment: OutgoingAttachment,
        surface: OutgoingAttachmentSurface
    ) -> OutgoingAttachmentControlDescriptor {
        let filename = OutgoingAttachmentStagingStore.safeBasename(attachment.filename)
        let size = formattedSize(attachment.byteCount)
        let visibleLabel = "\(filename) · \(size)"
        return descriptor(
            visibleLabel: visibleLabel,
            label: "Attachment \(filename)",
            hint: "Attached to this \(surface.context).",
            value: size,
            help: "\(visibleLabel) is attached to this \(surface.context).",
            identifier: "\(surface.rawValue).attachments.chip.\(opaqueIDComponent(attachment.id))"
        )
    }

    static func remove(
        for attachment: OutgoingAttachment,
        surface: OutgoingAttachmentSurface,
        isEnabled: Bool
    ) -> OutgoingAttachmentControlDescriptor {
        let filename = OutgoingAttachmentStagingStore.safeBasename(attachment.filename)
        let size = formattedSize(attachment.byteCount)
        return descriptor(
            visibleLabel: "Remove \(filename)",
            label: "Remove \(filename)",
            hint: "Removes this attachment from the \(surface.context).",
            value: size,
            help: isEnabled
                ? "Remove \(filename) from this \(surface.context)."
                : "Attachment removal is unavailable while sending.",
            identifier: "\(surface.rawValue).attachments.remove.\(opaqueIDComponent(attachment.id))"
        )
    }

    static func openPanel(
        for surface: OutgoingAttachmentSurface
    ) -> OutgoingAttachmentOpenPanelDescriptor {
        OutgoingAttachmentOpenPanelDescriptor(
            title: "Add Attachments",
            prompt: "Attach",
            message: "Choose one or more files to attach to this \(surface.context)."
        )
    }

    private static func descriptor(
        visibleLabel: String,
        label: String,
        hint: String,
        value: String,
        help: String,
        identifier: String
    ) -> OutgoingAttachmentControlDescriptor {
        OutgoingAttachmentControlDescriptor(
            visibleLabel: visibleLabel,
            label: label,
            hint: hint,
            value: value,
            help: help,
            identifier: identifier
        )
    }

    private static func availabilityValue(_ isEnabled: Bool) -> String {
        isEnabled ? "Available" : "Unavailable while sending"
    }

    private static func formattedSize(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    /// Valid staged attachments use opaque identifiers. A fail-closed fallback
    /// prevents malformed state from leaking a path through UI automation IDs.
    private static func opaqueIDComponent(_ id: String) -> String {
        guard let uuid = UUID(uuidString: id),
              id == uuid.uuidString.lowercased()
        else { return "invalid-id" }
        return id
    }
}
