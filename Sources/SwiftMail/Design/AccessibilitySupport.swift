// SPDX-License-Identifier: MIT

import Accessibility
import Foundation
import SwiftUI

@MainActor
enum AccessibilityAnnouncer {
    static func announce(_ message: String?) {
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines),
              !message.isEmpty
        else { return }
        AccessibilityNotification.Announcement(message).post()
    }
}

private struct AccessibilityAnnouncementModifier: ViewModifier {
    let message: String?

    func body(content: Content) -> some View {
        content.onChange(of: message, initial: true) { _, message in
            AccessibilityAnnouncer.announce(message)
        }
    }
}

extension View {
    /// Announces transient status that appears without moving accessibility
    /// focus. The system delivers it only when assistive technology is active.
    func accessibilityAnnouncement(_ message: String?) -> some View {
        modifier(AccessibilityAnnouncementModifier(message: message))
    }
}

enum MotionPolicy {
    static func allowsDecorativeMotion(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }
}

extension MailThread {
    var accessibilityLabel: String {
        subject.isEmpty ? sender : "\(sender), \(subject)"
    }

    var accessibilityValue: String {
        var values = [isUnread ? "Unread" : "Read"]
        if messageCount > 1 { values.append("\(messageCount) messages") }
        if !attachmentNames.isEmpty { values.append("\(attachmentNames.count) attachments") }
        if !rowDateLabel.isEmpty { values.append(rowDateLabel) }
        return values.joined(separator: ", ")
    }
}
