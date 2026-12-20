// SPDX-License-Identifier: MIT

// Owns presentation-only application state shared by the main SwiftUI surfaces.
// Mailbox data and backend work deliberately remain in `MailStore` and
// `SwiftMailEngine`. Local interface and reading preferences live here.

import Foundation
import SwiftUI

/// Window state includes overlays, sidebar visibility and the active category.
@Observable
final class AppUI {
    enum Overlay: Equatable { case none, compose, commandPalette, zen }

    struct ReadingScrollRequest: Equatable {
        let revision: UInt64
        let direction: ReadingScrollDirection
    }

    static let categories = CategoryMapper.gmailCategories + [CategoryMapper.otherCategory]

    var overlay: Overlay = .none {
        didSet {
            // Every compose entry point assigns `overlay` (toggle, palette,
            // forward, drafts), so `compose.open` starts on the state edge.
            guard overlay != oldValue else { return }
            if overlay != .none { showsCalendar = false }
            if overlay == .compose {
                AppSignposts.composeOpenRequested()
            } else if oldValue == .compose {
                AppSignposts.composeOpenPresented()
            }
        }
    }
    var showsCalendar = false
    var sidebarVisible = UserDefaults.standard.object(forKey: "swiftmail.sidebar.visible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "swiftmail.sidebar.visible") }
    }
    var mailSearchSeed = ""
    var activeCategory = CategoryMapper.priorityCategory
    var showSettings = false
    var showOutbox = false
    /// Raw SettingsSection id requested by the surface that opens Settings.
    var settingsInitialSectionID = "general"
    var showAccountMenu = false
    private(set) var readingScrollRequest: ReadingScrollRequest?
    private var readingScrollRevision: UInt64 = 0
    /// Snooze picker floats above whatever surface asked for it (list, reading
    /// pane, or zen), so it lives outside the exclusive `overlay` enum.
    var showSnoozePicker = false
    var showFollowUpPicker = false
    var showLabelPicker = false
    var appearance: Appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "swiftmail.appearance") ?? "") ?? .system {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "swiftmail.appearance") }
    }
    var loadRemoteImages = UserDefaults.standard.object(forKey: "swiftmail.email.loadRemoteImages") as? Bool ?? true {
        didSet { UserDefaults.standard.set(loadRemoteImages, forKey: "swiftmail.email.loadRemoteImages") }
    }
    var useDarkMessageBackgrounds: Bool =
        UserDefaults.standard.object(forKey: "swiftmail.email.useDarkBackgrounds") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(
                useDarkMessageBackgrounds,
                forKey: "swiftmail.email.useDarkBackgrounds"
            )
        }
    }

    func rendersEmailDark(systemColorScheme: ColorScheme) -> Bool {
        appearance.rendersEmailDark(
            systemColorScheme: systemColorScheme,
            useDarkMessageBackgrounds: useDarkMessageBackgrounds
        )
    }

    func toggle(_ o: Overlay) {
        overlay = (overlay == o) ? .none : o
    }
    func closeOverlay() { overlay = .none }
    func requestReadingScroll(_ direction: ReadingScrollDirection) {
        readingScrollRevision &+= 1
        readingScrollRequest = ReadingScrollRequest(
            revision: readingScrollRevision,
            direction: direction
        )
    }
    func cycleCategory(_ d: Int, among categories: [String] = AppUI.categories) {
        guard !categories.isEmpty else { return }
        let i = categories.firstIndex(of: activeCategory) ?? 0
        activeCategory = categories[(i + d + categories.count) % categories.count]
    }
    func reconcileCategory(among categories: [String]) {
        guard !categories.isEmpty, !categories.contains(activeCategory) else { return }
        activeCategory = categories.contains(CategoryMapper.priorityCategory)
            ? CategoryMapper.priorityCategory
            : categories.first!
    }
    func presentSettings(sectionID: String = "general") {
        settingsInitialSectionID = sectionID
        showSettings = true
    }
}
