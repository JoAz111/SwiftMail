// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine Draft Lifecycle Message ID layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import CryptoKit
import Foundation

enum DraftLifecycleMessageID {
    static func make(accountID: String, draftID: String, createdAt: Date) -> String {
        var source = Data()
        append(accountID, to: &source)
        append(draftID, to: &source)
        var timestamp = createdAt.timeIntervalSinceReferenceDate.bitPattern.bigEndian
        withUnsafeBytes(of: &timestamp) { source.append(contentsOf: $0) }

        let digest = SHA256.hash(data: source)
        let opaqueID = digest.map { String(format: "%02x", $0) }.joined()
        return "<zenmail-draft-\(opaqueID)@drafts.zenmail.local>"
    }

    private static func append(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        var length = UInt64(bytes.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(bytes)
    }
}
