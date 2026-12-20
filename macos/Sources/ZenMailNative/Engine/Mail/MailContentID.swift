// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine Mail Content ID layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import Foundation

enum MailContentID {
    static func normalizedIdentifier(_ value: String?) -> String? {
        guard var value else { return nil }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("cid:") {
            value.removeFirst(4)
        }
        value = value.removingPercentEncoding ?? value
        value = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return value.isEmpty ? nil : value
    }

    static func normalizedReference(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("cid:") else { return nil }
        return normalizedIdentifier(trimmed)
    }
}
