// SPDX-License-Identifier: MIT

// Presents SwiftMail settings navigation and the General, Accounts, Appearance,
// Signature, Vacation, AI and Shortcuts panes. SettingsStore owns caching and
// backend mutations; this file owns pane-local form state and reusable settings chrome.

import SwiftUI

/// Full-page settings pane. Opened with ⌘, ; closed with Esc or "Back to app".
/// Visual language: grouped sidebar navigation with search, sectioned rows,
/// right-aligned native controls, and generous desktop whitespace.
struct SettingsView: View {
    @Bindable var ui: AppUI
    @Bindable var settings: SettingsStore
    @Bindable var auth: AuthState
    @State private var section: SettingsSection
    @State private var query = ""

    init(
        ui: AppUI,
        settings: SettingsStore,
        auth: AuthState,
        initialSection: SettingsSection = .general
    ) {
        self.ui = ui
        self.settings = settings
        self.auth = auth
        _section = State(initialValue: initialSection)
    }

    private static let navGroups: [(title: String, sections: [SettingsSection])] = [
        ("Personal", [.general, .accounts, .appearance]),
        ("Mail", [.signature, .vacation]),
        ("App", [.ai, .shortcuts]),
    ]

    var body: some View {
        HStack(spacing: 0) {
            nav
            Rectangle()
                .fill(AppPalette.borderSolid)
                .frame(width: 1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.bgPrimary)
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { ui.showSettings = false }
    }

    // MARK: Sidebar

    private var nav: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { ui.showSettings = false } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.left")
                        .font(.system(size: LayoutMetrics.navigationIconSize, weight: .medium))
                    Text("Back to app")
                        .mailTypography(13)
                    Spacer()
                }
                .foregroundStyle(AppPalette.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(MailButtonStyle(.row))
            .accessibilityIdentifier("settings.back")
            .padding(.top, 44)
            .padding(.bottom, 10)

            searchField
                .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Self.navGroups, id: \.title) { group in
                        let visible = group.sections
                            .filter(matchesQuery)
                        if !visible.isEmpty {
                            Text(group.title)
                                .mailTypography(12, .medium)
                                .foregroundStyle(AppPalette.textMuted)
                                .padding(.horizontal, 10)
                                .padding(.top, 18)
                                .padding(.bottom, 6)

                            ForEach(visible) { s in
                                navRow(s)
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 12)
        .frame(width: 240)
        .background(AppPalette.bgSecondary)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: LayoutMetrics.navigationIconSize))
                .foregroundStyle(AppPalette.textMuted)
            TextField("Search settings...", text: $query)
                .textFieldStyle(.plain)
                .mailTypography(12.5)
                .foregroundStyle(AppPalette.textPrimary)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            AppPalette.bgPrimary,
            in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                .stroke(AppPalette.border, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.035), radius: 2, y: 1)
    }

    private func navRow(_ s: SettingsSection) -> some View {
        SettingsNavigationRow(
            section: s,
            isSelected: section == s,
            action: { section = s }
        )
    }

    private func matchesQuery(_ s: SettingsSection) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return s.title.localizedCaseInsensitiveContains(q)
            || s.keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    // MARK: Content

    var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                Text(section.title)
                    .mailTypography(24, .semibold)
                    .foregroundStyle(AppPalette.textPrimary)
                    .accessibilityAddTraits(.isHeader)

                switch section {
                case .general: GeneralPane(settings: settings, loadRemoteImages: $ui.loadRemoteImages)
                case .accounts: AccountsPane(settings: settings, auth: auth)
                case .appearance: AppearancePicker(ui: ui)
                case .signature: SignaturePane(settings: settings)
                case .vacation: VacationPane(settings: settings)
                case .ai: AIPane(settings: settings)
                case .shortcuts: ShortcutsPane()
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.top, 56)
            .padding(.bottom, 64)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(AppPalette.bgPrimary)
        .task(id: "\(section.rawValue):\(auth.activeAccountID ?? "none")") {
            await settings.load(section)
        }
    }
}

// MARK: - Building blocks

private struct SettingsNavigationRow: View {
    @Environment(\.decorativeMotionAllowed) var motionAllowed
    let section: SettingsSection
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: LayoutMetrics.navigationIconSize + 1))
                    .frame(width: 18)
                Text(section.title)
                    .mailTypography(14)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? AppPalette.navActive
                    : (isHovered ? AppPalette.bgHover : .clear),
                in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                        .stroke(AppPalette.border.opacity(0.55), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.section.\(section.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .foregroundStyle(isSelected ? AppPalette.textPrimary : AppPalette.textSecondary)
        .animation(motionAllowed ? AppAnimation.release : nil, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, accounts, appearance, signature, vacation, ai, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .accounts: "Accounts"
        case .appearance: "Appearance"
        case .signature: "Signature"
        case .vacation: "Vacation"
        case .ai: "AI"
        case .shortcuts: "Shortcuts"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .accounts: "person.crop.circle"
        case .appearance: "paintbrush"
        case .signature: "signature"
        case .vacation: "airplane"
        case .ai: "sparkles"
        case .shortcuts: "keyboard"
        }
    }

    /// Search terms for the sidebar settings filter, beyond the title.
    var keywords: [String] {
        switch self {
        case .general: ["diagnostics", "version", "about", "undo send", "split inbox", "gmail", "categories"]
        case .accounts: ["google", "gmail", "email"]
        case .appearance: ["theme", "dark", "light", "system"]
        case .signature: ["identity", "send as"]
        case .vacation: ["auto-reply", "away", "out of office", "responder"]
        case .ai: ["assistant", "agent", "classification", "apple intelligence", "smart"]
        case .shortcuts: ["keyboard", "keys", "hotkeys"]
        }
    }
}
