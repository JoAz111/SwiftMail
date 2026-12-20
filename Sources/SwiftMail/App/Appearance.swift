// SPDX-License-Identifier: MIT

// Maps SwiftMail's persisted appearance preference to AppKit window appearance and
// email-rendering color decisions. It does not mutate `NSApp` or WebKit itself;
// callers apply the returned values at their respective UI boundaries.

import SwiftUI
import AppKit

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    func rendersEmailDark(
        systemColorScheme: ColorScheme,
        useDarkMessageBackgrounds: Bool = true
    ) -> Bool {
        guard useDarkMessageBackgrounds else { return false }
        return switch self {
        case .system:
            systemColorScheme == .dark
        case .light:
            false
        case .dark:
            true
        }
    }
}
