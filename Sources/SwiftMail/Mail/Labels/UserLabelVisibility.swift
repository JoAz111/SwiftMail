// SPDX-License-Identifier: MIT

import Foundation

enum UserLabelVisibility {
    private static let reservedNamespace = "swiftmail/"

    static func isVisible(_ label: GmailLabel) -> Bool {
        isVisibleName(label.name)
    }

    static func isVisibleName(_ name: String) -> Bool {
        !name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix(reservedNamespace)
    }

    static func visibleLabels(_ labels: [GmailLabel]) -> [GmailLabel] {
        labels.filter(isVisible)
    }
}
