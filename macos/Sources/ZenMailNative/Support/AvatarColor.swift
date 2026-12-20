// SPDX-License-Identifier: MIT

// Resolves stable account and sender avatar colors from backend values or deterministic
// seeds. It creates SwiftUI colors only; avatar loading and image caching live in the
// avatar services and views.

import Foundation
import SwiftUI

/// Account avatars use the backend-assigned color so every surface (sidebar,
/// dropdown) shows the same hue; a broken/missing hex falls back to the first
/// backend/Svelte account palette color.
enum AccountAvatar {
    static func color(for account: Account) -> Color {
        let color = account.avatarColor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized = color.hasPrefix("#") ? color : "#\(color)"
        guard AvatarColor.paletteHexes.contains(normalized) else { return Color(hex: AvatarColor.palette[0]) }
        return Color(hexString: normalized) ?? Color(hex: AvatarColor.palette[0])
    }
}

extension Color {
    /// Parse "#RRGGBB" (leading # optional); nil for anything else.
    init?(hexString: String) {
        let hex = hexString.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard hex.count == 6, let value = UInt(hex, radix: 16) else { return nil }
        self.init(hex: value)
    }
}

enum AvatarColor {
    static let palette: [UInt] = [
        0xe67e22, 0x3498db, 0x2ecc71, 0x9b59b6, 0xe74c3c, 0x1abc9c, 0xf39c12, 0x8e44ad, 0x16a085,
    ]
    static let paletteHexes = Set(palette.map { String(format: "#%06x", $0) })

    static func hueIndex(for seed: String) -> Int {
        colorIndex(for: seed)
    }

    static func tint(for seed: String) -> Color {
        _ = seed
        return .white
    }

    static func fill(for seed: String) -> Color {
        Color(hex: palette[colorIndex(for: seed)])
    }

    static func hex(for seed: String) -> String {
        String(format: "#%06x", palette[colorIndex(for: seed)])
    }

    private static func colorIndex(for seed: String) -> Int {
        var hash: Int32 = 0
        for codeUnit in seed.utf16 {
            hash = hash &* 31 &+ Int32(codeUnit)
        }
        return Int(hash.magnitude) % palette.count
    }
}
