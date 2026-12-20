// SPDX-License-Identifier: MIT

// Presents ZenMail settings navigation and the General, Accounts, Appearance,
// Signature, Vacation, AI and Shortcuts panes. SettingsStore owns caching and
// backend mutations; this file owns pane-local form state and reusable settings chrome.

import SwiftUI
import InfomaniakRichHTMLEditor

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
                .fill(ZenPalette.borderSolid)
                .frame(width: 1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZenPalette.bgPrimary)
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
                        .font(.system(size: ZenMetrics.navigationIconSize, weight: .medium))
                    Text("Back to app")
                        .zenTypography(13)
                    Spacer()
                }
                .foregroundStyle(ZenPalette.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(ZenButtonStyle(.row))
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
                                .zenTypography(12, .medium)
                                .foregroundStyle(ZenPalette.textMuted)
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
        .background(ZenPalette.bgSecondary)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: ZenMetrics.navigationIconSize))
                .foregroundStyle(ZenPalette.textMuted)
            TextField("Search settings...", text: $query)
                .textFieldStyle(.plain)
                .zenTypography(12.5)
                .foregroundStyle(ZenPalette.textPrimary)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            ZenPalette.bgPrimary,
            in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                .stroke(ZenPalette.border, lineWidth: 1)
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

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                Text(section.title)
                    .zenTypography(24, .semibold)
                    .foregroundStyle(ZenPalette.textPrimary)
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
        .background(ZenPalette.bgPrimary)
        .task(id: "\(section.rawValue):\(auth.activeAccountID ?? "none")") {
            await settings.load(section)
        }
    }
}

// MARK: - Building blocks

private struct SettingsNavigationRow: View {
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    let section: SettingsSection
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: ZenMetrics.navigationIconSize + 1))
                    .frame(width: 18)
                Text(section.title)
                    .zenTypography(14)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? ZenPalette.navActive
                    : (isHovered ? ZenPalette.bgHover : .clear),
                in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                        .stroke(ZenPalette.border.opacity(0.55), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.section.\(section.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .foregroundStyle(isSelected ? ZenPalette.textPrimary : ZenPalette.textSecondary)
        .animation(motionAllowed ? ZenAnim.release : nil, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// One semantic block in a pane: heading, optional explanation, then content.
private struct SettingsSectionBlock<Content: View>: View {
    let title: String
    var blurb: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, blurb: blurb)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One outlined container holding related setting rows.
private struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }
}

private struct SettingsGroupDivider: View {
    var body: some View {
        Divider()
            .overlay(ZenPalette.border)
            .padding(.horizontal, 16)
    }
}

/// One settings row: title + optional description on the left, one distinct
/// control or action on the right.
private struct SettingsCard<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .zenTypography(13, .medium)
                    .foregroundStyle(ZenPalette.textPrimary)
                if let detail {
                    Text(detail)
                        .zenTypography(12)
                        .foregroundStyle(ZenPalette.textMuted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 24)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 58)
    }
}

/// A card whose content stacks vertically (editors, lists, forms).
private struct SettingsStackCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsGroupSurface()
    }
}

private extension View {
    func settingsGroupSurface() -> some View {
        background(
            ZenPalette.bgPrimary,
            in: RoundedRectangle(cornerRadius: ZenMetrics.cardRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ZenMetrics.cardRadius)
                .stroke(ZenPalette.border, lineWidth: 1)
        }
    }
}

/// Section header inside a pane ("Permissions"-style), with optional blurb.
private struct SectionHeader: View {
    let title: String
    var blurb: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .zenTypography(15, .semibold)
                .foregroundStyle(ZenPalette.textPrimary)
            if let blurb {
                Text(blurb)
                    .zenTypography(12.5)
                    .foregroundStyle(ZenPalette.textMuted)
                    .lineSpacing(2)
            }
        }
    }
}

private struct SettingSwitch: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

/// Inline error line shown under a pane's controls when a backend call fails.
private struct InlineError: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .zenTypography(12)
                .foregroundStyle(ZenPalette.statusError)
                .accessibilityAnnouncement(message)
        }
    }
}

private struct SecondaryButton: View {
    let title: String
    var destructive = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .zenTypography(12, .medium)
                .foregroundStyle(destructive ? Color(nsColor: .systemRed) : ZenPalette.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    ZenPalette.bgPrimary,
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                        .stroke(ZenPalette.border, lineWidth: 1)
                }
        }
        .buttonStyle(ZenButtonStyle(.action))
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

private struct PrimaryButton: View {
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .zenTypography(13, .medium)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background(
                    Color(hex: 0x2A2A2E),
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                )
        }
        .buttonStyle(ZenButtonStyle(.action))
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

/// Small rounded text input matching the card row aesthetic.
private struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String
    var mono = false
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(mono ? ZenType.mono(12.5) : ZenType.sans(13))
            .tracking(mono ? 0 : ZenType.letterSpacing)
            .foregroundStyle(ZenPalette.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(ZenPalette.bgPrimary, in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius))
            .overlay(RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius).stroke(ZenPalette.border, lineWidth: 1))
            .onSubmit(onSubmit)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @AppStorage("shieldDomainLookups") private var domainLookups = false
    @Bindable var settings: SettingsStore
    @Binding var loadRemoteImages: Bool

    private static let appVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            SettingsSectionBlock(title: "Mail behavior") {
                SettingsGroup {
                    SettingsCard(
                        title: "Load remote images",
                        detail: "Download images when you open mail. Senders may see your IP address and when you read a message."
                    ) {
                        SettingSwitch(label: "Load remote images", isOn: $loadRemoteImages)
                    }
                    SettingsGroupDivider()
                    SettingsCard(title: "Check sender domain age",
                                 detail: "For suspicious mail, share the sender’s domain with its registry. Mail Shield also works offline.") {
                        SettingSwitch(label: "Check sender domain age", isOn: $domainLookups)
                    }
                    SettingsGroupDivider()
                    SettingsCard(
                        title: "Split Inbox",
                        detail: splitInboxDetail
                    ) {
                        Picker("Split Inbox", selection: Binding(
                            get: { settings.splitInbox.mode },
                            set: { settings.setSplitInboxMode($0) }
                        )) {
                            ForEach(SplitInboxMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 120)
                    }

                    if settings.splitInbox.mode == .ai {
                        SettingsGroupDivider()

                        SettingsCard(
                            title: "AI splits",
                            detail: "Anything not selected appears in Other"
                        ) {
                            Menu {
                                ForEach(
                                    MailIntelligenceCategory.allCases.filter { $0 != .other },
                                    id: \.self
                                ) { category in
                                    Toggle(category.displayName, isOn: Binding(
                                        get: { settings.splitInbox.aiCategories.contains(category) },
                                        set: {
                                            settings.setSplitInboxAICategory(
                                                category,
                                                enabled: $0
                                            )
                                        }
                                    ))
                                }
                            } label: {
                                Text("\(settings.splitInbox.aiCategories.count) selected")
                                    .zenTypography(12)
                            }
                            .menuStyle(.borderlessButton)
                            .frame(width: 120)
                        }
                    }

                    SettingsGroupDivider()

                    SettingsCard(
                        title: "Undo Send",
                        detail: "Delay delivery briefly so a send can be cancelled"
                    ) {
                        Picker("Undo Send", selection: Binding(
                            get: { settings.undoSendDelaySeconds },
                            set: { settings.setUndoSendDelaySeconds($0) }
                        )) {
                            ForEach(SettingsStore.undoSendDelayOptions, id: \.self) { seconds in
                                Text(seconds == 0 ? "Off" : "\(seconds) seconds").tag(seconds)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 120)
                    }

                    SettingsGroupDivider()

                    SettingsCard(
                        title: "Default email app",
                        detail: settings.isDefaultMailApp
                            ? "SwiftMail opens mailto links"
                            : "Use SwiftMail when another app starts an email"
                    ) {
                        SecondaryButton(
                            title: settings.isDefaultMailApp ? "Default" : "Make Default",
                            disabled: settings.isDefaultMailApp || settings.defaultMailAppBusy
                        ) {
                            Task { await settings.makeDefaultMailApp() }
                        }
                    }
                }
            }

            SettingsSectionBlock(
                title: "Notifications",
                blurb: "These choices apply only to the active Gmail account."
            ) {
                SettingsGroup {
                    SettingsCard(
                        title: "New mail notifications",
                        detail: "Show an alert when new messages arrive"
                    ) {
                        SettingSwitch(label: "New mail notifications", isOn: Binding(
                            get: { settings.notificationEnabled },
                            set: { settings.setNotificationEnabled($0) }
                        ))
                    }

                    SettingsGroupDivider()

                    SettingsCard(
                        title: "Notification sound",
                        detail: "Play a sound with new mail alerts"
                    ) {
                        SettingSwitch(label: "Notification sound", isOn: Binding(
                            get: { settings.notificationSoundEnabled },
                            set: { settings.setNotificationSoundEnabled($0) }
                        ))
                        .disabled(!settings.notificationEnabled)
                    }

                    SettingsGroupDivider()

                    SettingsCard(
                        title: "macOS notification settings",
                        detail: "Manage alerts, badges, and delivery in System Settings"
                    ) {
                        SecondaryButton(title: "Open Settings") {
                            Task { await settings.openNotificationSystemSettings() }
                        }
                    }
                }

                InlineError(message: settings.lastError)
            }

            SettingsSectionBlock(
                title: "Diagnostics",
                blurb: "SwiftMail v\(Self.appVersion) · MIT License"
            ) {
                SettingsGroup {
                    SettingsCard(
                        title: "Local diagnostics",
                        detail: "Create a private archive and reveal it in Finder."
                    ) {
                        SecondaryButton(
                            title: "Export…",
                            disabled: settings.diagnosticsExportBusy || !settings.diagnosticsAvailable
                        ) {
                            Task { @MainActor in
                                if let archive = await settings.exportDiagnostics() {
                                    NSWorkspace.shared.activateFileViewerSelecting([archive])
                                }
                            }
                        }
                    }

                }

                InlineError(message: settings.diagnosticsExportError)

                if !settings.retainedDiagnosticsFileName.isEmpty {
                    Text("Diagnostics archive: \(settings.retainedDiagnosticsFileName)")
                        .zenTypography(12)
                        .foregroundStyle(ZenPalette.textMuted)
                }
            }
        }
    }

    private var splitInboxDetail: String {
        switch settings.splitInbox.mode {
        case .gmail: "Use Gmail’s existing inbox categories"
        case .ai: "Organize incoming mail with on-device classification"
        case .off: "Show every message in one Inbox"
        }
    }
}

// MARK: - Accounts

struct GoogleAccessFields: View {
    @Binding var access: GoogleMailboxAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Google OAuth client ID").zenTypography(12, .semibold)
            TextField("…apps.googleusercontent.com", text: Binding(
                get: { access.clientID },
                set: { access.clientID = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            ))
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Google OAuth client ID")
            .accessibilityIdentifier("google-client-id")
            Text(access.clientID.isEmpty || access.isValid
                 ? "Use the iOS client ID from your own Google Cloud project."
                 : "Enter the full client ID ending in .apps.googleusercontent.com.")
                .foregroundStyle(access.clientID.isEmpty || access.isValid ? ZenPalette.textSecondary : ZenPalette.statusError)
            Toggle("Use Google Calendar", isOn: $access.calendarEnabled)
                .accessibilityIdentifier("google-calendar")
                .help("Enable Google Calendar API in your project to view calendars and manage events.")
            Toggle("Listen for new mail with IMAP IDLE", isOn: $access.idleEnabled)
                .accessibilityIdentifier("google-imap-idle")
            Text(access.idleEnabled
                 ? "Google requires full mail access, including permanent deletion. SwiftMail uses IMAP only to listen for changes while it’s running."
                 : "SwiftMail checks for changes periodically and when your Mac wakes or reconnects.")
                .foregroundStyle(ZenPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .zenTypography(12)
        .foregroundStyle(ZenPalette.textPrimary)
    }
}

private struct GoogleAccessSheet: View {
    let account: Account?
    @Bindable var auth: AuthState
    @Bindable var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var access = GoogleMailboxAccess(clientID: NativeOAuthClient.Configuration.live().clientID ?? "")
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(account?.email ?? "Add Google account").zenTypography(17, .semibold)
            GoogleAccessFields(access: $access).disabled(!loaded || auth.isAuthenticating)
            InlineError(message: error)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(auth.isAuthenticating)
                Button(account == nil ? "Continue with Google" : "Reconnect with Google") {
                    Task {
                        error = nil
                        await settings.addAccount {
                            let success: Bool
                            if let account {
                                success = await auth.runReconnect(account: account, access: access)
                            } else {
                                success = await auth.addAccount(access: access)
                            }
                            if success { dismiss() } else { error = auth.lastError }
                            return auth.accounts
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!loaded || !access.isValid || auth.isAuthenticating || settings.accountActionBusy)
            }
        }
        .padding(24)
        .frame(width: 450)
        .background(ZenPalette.bgPrimary)
        .interactiveDismissDisabled(auth.isAuthenticating)
        .task {
            do {
                if let account { access = try await auth.googleAccess(for: account) }
                loaded = true
            } catch {
                self.error = "Couldn’t read the saved Google settings. Check Keychain access and try again."
            }
        }
    }
}

private struct AccountsPane: View {
    private struct GoogleEditor: Identifiable {
        let id = UUID()
        let account: Account?
    }

    @Bindable var settings: SettingsStore
    @Bindable var auth: AuthState
    @State private var editor: GoogleEditor?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 16) {
                SectionHeader(
                    title: "Connected accounts",
                    blurb: "Google accounts connected to SwiftMail."
                )
                Spacer()
                SecondaryButton(title: "Add Account", disabled: settings.accountActionBusy) {
                    editor = GoogleEditor(account: nil)
                }
            }

            if !settings.accounts.isEmpty {
                SettingsGroup {
                    ForEach(Array(settings.accounts.enumerated()), id: \.element.id) { index, account in
                        SettingsCard(
                            title: account.displayName ?? account.email,
                            detail: account.displayName != nil ? account.email : nil
                        ) {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(AccountAvatar.color(for: account))
                                    .frame(width: 26, height: 26)
                                    .overlay(
                                        Text(String((account.displayName ?? account.email).prefix(1)).uppercased())
                                            .zenTypography(11, .semibold)
                                            .foregroundStyle(Color.white)
                                    )
                                SecondaryButton(title: "Google settings", disabled: settings.accountActionBusy) {
                                    editor = GoogleEditor(account: account)
                                }
                                SecondaryButton(
                                    title: "Remove",
                                    destructive: true,
                                    disabled: settings.accountActionBusy
                                ) { settings.requestAccountRemoval(account) }
                            }
                        }

                        if index < settings.accounts.count - 1 {
                            SettingsGroupDivider()
                        }
                    }
                }
            } else if settings.accountsLoaded {
                SettingsGroup {
                    SettingsCard(
                        title: "No accounts connected",
                        detail: "Add a Google account to start receiving mail."
                    ) {
                        EmptyView()
                    }
                }
            }

            InlineError(message: settings.accountActionError == nil ? nil : auth.lastError ?? settings.accountActionError)
        }
        .sheet(item: $editor) { selected in
            GoogleAccessSheet(account: selected.account, auth: auth, settings: settings)
        }
        .confirmationDialog(
            "Remove account?",
            isPresented: Binding(
                get: { settings.pendingAccountRemoval != nil },
                set: { if !$0 { settings.cancelAccountRemoval() } }
            ),
            titleVisibility: .visible,
            presenting: settings.pendingAccountRemoval
        ) { account in
            Button("Remove", role: .destructive) {
                settings.confirmAccountRemoval(account) { id in
                    await auth.removeAccount(id: id)
                }
            }
            Button("Cancel", role: .cancel) { settings.cancelAccountRemoval() }
        } message: { _ in
            Text("This removes cached mail and attachment previews from this Mac. Unfinished mail blocks removal. Messages in Gmail and files saved to Downloads stay where they are.")
        }
    }
}

// MARK: - Signature

private struct SignaturePane: View {
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @Bindable var settings: SettingsStore
    @State private var selectedEmail = ""
    @State private var html = ""
    @State private var saving = false
    @State private var savedFlash = false
    @StateObject private var attributes = TextAttributes()

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            if settings.identities.count > 1 {
                SettingsSectionBlock(title: "Identity") {
                    SettingsGroup {
                        SettingsCard(
                            title: "Send-as address",
                            detail: "The address this signature belongs to"
                        ) {
                            Picker("Identity", selection: $selectedEmail) {
                                ForEach(settings.identities) { identity in
                                    Text(identity.isPrimary ? "\(identity.label) (primary)" : identity.label)
                                        .tag(identity.email)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 280)
                        }
                    }
                }
            }

            SettingsSectionBlock(
                title: "Signature",
                blurb: "Used for new messages sent from SwiftMail."
            ) {
                SettingsStackCard {
                    SettingsRichTextEditor(label: "Signature", html: $html, attributes: attributes)
                        .id(selectedEmail) // recreate the editor when switching identities

                    HStack(spacing: 12) {
                        PrimaryButton(
                            title: saving ? "Saving..." : "Save",
                            disabled: saving || selectedEmail.isEmpty
                        ) {
                            save()
                        }
                        if savedFlash {
                            Text("Signature saved")
                                .zenTypography(12)
                                .foregroundStyle(ZenPalette.textMuted)
                                .transition(.opacity)
                                .accessibilityAnnouncement("Signature saved")
                        }
                        InlineError(message: settings.lastError)
                    }
                }
            }

            if settings.identitiesLoaded && settings.identities.isEmpty {
                Text("No send-as identities found. Sign in to a Gmail account first.")
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textMuted)
            }
        }
        .onChange(of: settings.identities, initial: true) { _, identities in
            guard selectedEmail.isEmpty, let first = identities.first(where: \.isPrimary) ?? identities.first else { return }
            selectedEmail = first.email
            html = first.signatureHTML
        }
        .onChange(of: selectedEmail) { _, email in
            html = settings.identities.first { $0.email == email }?.signatureHTML ?? ""
        }
    }

    private func save() {
        saving = true
        Task {
            let ok = await settings.saveSignature(email: selectedEmail, html: html)
            saving = false
            if ok {
                withAnimation(motionAllowed ? ZenAnim.release : nil) { savedFlash = true }
                try? await Task.sleep(for: .seconds(2))
                withAnimation(motionAllowed ? ZenAnim.release : nil) { savedFlash = false }
            }
        }
    }
}

// MARK: - Vacation

private struct VacationPane: View {
    @Bindable var settings: SettingsStore
    @State private var subject = ""
    @State private var bodyHTML = ""
    @State private var contactsOnly = false
    @State private var domainOnly = false
    @State private var startDate: Date?
    @State private var endDate: Date?
    @State private var saving = false
    @State private var hydrated = false
    @StateObject private var attributes = TextAttributes()

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            SettingsSectionBlock(title: "Availability") {
                SettingsGroup {
                    SettingsCard(
                        title: "Enable auto-reply",
                        detail: settings.vacation.enabled
                            ? "Gmail replies to incoming messages while this is on"
                            : "Vacation responder is off"
                    ) {
                        SettingSwitch(label: "Enable auto-reply", isOn: Binding(
                            get: { settings.vacation.enabled },
                            set: { _ in Task { await settings.toggleVacationEnabled() } }
                        ))
                    }
                }
            }

            SettingsSectionBlock(title: "Auto-reply message") {
                SettingsStackCard {
                    fieldLabel("Subject")
                    SettingsTextField(placeholder: "Out of office", text: $subject)

                    fieldLabel("Message")
                    SettingsRichTextEditor(
                        label: "Auto-reply message",
                        html: $bodyHTML,
                        attributes: attributes
                    )
                    .id(hydrated) // recreate once real content arrives
                }
            }

            SettingsSectionBlock(title: "Schedule & audience") {
                SettingsStackCard {
                    HStack(spacing: 28) {
                        optionalDate("Start date", date: $startDate)
                        optionalDate("End date", date: $endDate)
                    }

                    Divider()
                        .overlay(ZenPalette.border)

                    Toggle("Only reply to people in my contacts", isOn: $contactsOnly)
                        .toggleStyle(.checkbox)
                        .zenTypography(13)
                    Toggle("Only reply to people in my organization", isOn: $domainOnly)
                        .toggleStyle(.checkbox)
                        .zenTypography(13)
                }

                HStack(spacing: 12) {
                    PrimaryButton(title: saving ? "Saving..." : "Save", disabled: saving) {
                        save()
                    }
                    InlineError(message: settings.lastError)
                }
            }
        }
        .onChange(of: settings.vacationLoaded, initial: true) { _, loaded in
            guard loaded, !hydrated else { return }
            let v = settings.vacation
            subject = v.subject
            bodyHTML = v.bodyHTML
            contactsOnly = v.contactsOnly
            domainOnly = v.domainOnly
            startDate = v.startDate
            endDate = v.endDate
            hydrated = true
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .zenTypography(12, .medium)
            .foregroundStyle(ZenPalette.textSecondary)
    }

    /// A date field that can be unset, like the empty date inputs in the Svelte pane.
    private func optionalDate(_ label: String, date: Binding<Date?>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(label, isOn: Binding(
                get: { date.wrappedValue != nil },
                set: { date.wrappedValue = $0 ? Date() : nil }
            ))
            .toggleStyle(.checkbox)
            .zenTypography(12, .medium)

            if let value = date.wrappedValue {
                DatePicker(
                    label,
                    selection: Binding(get: { value }, set: { date.wrappedValue = $0 }),
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
            }
        }
    }

    private func save() {
        saving = true
        Task {
            _ = await settings.saveVacation(VacationSettings(
                enabled: settings.vacation.enabled,
                subject: subject,
                bodyHTML: bodyHTML,
                contactsOnly: contactsOnly,
                domainOnly: domainOnly,
                startDate: startDate,
                endDate: endDate
            ))
            saving = false
        }
    }
}

// MARK: - AI

private struct AIPane: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            SettingsSectionBlock(
                title: "On-device features",
                blurb: "Private intelligence that runs locally on this Mac."
            ) {
                SettingsGroup {
                    switch settings.mailIntelligenceAvailability {
                    case .available:
                        SettingsCard(
                            title: "Thread Summaries",
                            detail: "Create concise summaries on demand using Apple Intelligence on this Mac."
                        ) {
                            SettingSwitch(label: "Thread Summaries", isOn: Binding(
                                get: { settings.ai.summariesEnabled },
                                set: { settings.setSummariesEnabled($0) }
                            ))
                        }
                    case .appleIntelligenceDisabled:
                        unavailable("Enable Apple Intelligence in System Settings to use on-device smart features.")
                    case .modelNotReady:
                        unavailable("The on-device model is not ready yet. Try again after its download completes.")
                    case .unavailable:
                        unavailable("On-device smart features are not available on this Mac.")
                    }
                }

                InlineError(message: settings.lastError)
            }
        }
    }

    private func unavailable(_ text: String) -> some View {
        SettingsCard(title: "Smart features unavailable", detail: text) { EmptyView() }
    }
}

// MARK: - Shortcuts

private struct ShortcutsPane: View {
    private static let groups: [(title: String, rows: [(keys: String, action: String)])] = [
        ("Navigation", [
            ("J / K", "Navigate emails"),
            ("Tab / ⇧Tab", "Cycle inbox tabs"),
            ("⌘K", "Search"),
            ("G then I", "Open Inbox"),
            ("G then D", "Open Drafts"),
            ("G then T", "Open Sent"),
            ("G then S", "Open Starred"),
            ("G then H", "Open Snoozed"),
            ("G then A", "Open All Mail"),
            ("G then !", "Open Spam"),
            ("⌘S", "Toggle sidebar"),
            ("Esc", "Close modal / palette"),
        ]),
        ("Actions", [
            ("E", "Archive (Done)"),
            ("H", "Snooze"),
            ("U", "Mark unread"),
            ("#", "Move to Trash"),
            ("R", "Reply"),
            ("↵", "Reply all"),
            ("F", "Forward"),
            ("C", "Compose"),
            ("⌘↵", "Send"),
            ("Z", "Zen Mode"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            ForEach(Self.groups, id: \.title) { group in
                SettingsSectionBlock(title: group.title) {
                    SettingsStackCard {
                        VStack(spacing: 0) {
                            ForEach(Array(group.rows.enumerated()), id: \.element.action) { index, row in
                                HStack {
                                    Text(row.action)
                                        .zenTypography(13)
                                        .foregroundStyle(ZenPalette.textPrimary)
                                    Spacer()
                                    Text(row.keys)
                                        .font(ZenType.mono(11))
                                        .foregroundStyle(ZenPalette.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            ZenPalette.bgHover,
                                            in: RoundedRectangle(cornerRadius: 5)
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 5)
                                                .stroke(ZenPalette.border, lineWidth: 1)
                                        }
                                }
                                .padding(.vertical, 6)

                                if index < group.rows.count - 1 {
                                    Divider().overlay(ZenPalette.border.opacity(0.6))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Rich text editor (signature / vacation body)

/// Shared minimal rich-text editor used by the Signature and Vacation panes,
/// themed like the compose editor.
private struct SettingsRichTextEditor: View {
    let label: String
    @Binding var html: String
    @ObservedObject var attributes: TextAttributes

    var body: some View {
        RichHTMLEditor(html: $html, textAttributes: attributes)
            .editorCSS(Self.editorCSS)
            .introspectEditor { editorView in
                editorView.webView.setValue(false, forKey: "drawsBackground")
            }
            .frame(minHeight: 140)
            .accessibilityLabel(label)
            .padding(8)
            .background(
                ZenPalette.bgHover,
                in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                    .stroke(ZenPalette.border, lineWidth: 1)
            }
    }

    private static let editorCSS = """
    :root { color-scheme: light dark; }
    html, body { height: 100%; margin: 0; padding: 0; background: transparent; }
    #swift-rich-html-editor { min-height: 100%; box-sizing: border-box; outline: none; \
    color: #1c1c1e; caret-color: #1c1c1e; \
    font-family: -apple-system, system-ui, "SF Pro Text", sans-serif; \
    font-size: 13px; line-height: 1.55; }
    @media (prefers-color-scheme: dark) { #swift-rich-html-editor { color: #f2f2f7; caret-color: #f2f2f7; } }
    a { color: #2563eb; }
    @media (prefers-color-scheme: dark) { a { color: #6ea0ff; } }
    ::selection { background: rgba(127,127,127,0.28); }
    """
}

// MARK: - Appearance Picker

private struct AppearancePicker: View {
    @Bindable var ui: AppUI

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            SettingsSectionBlock(
                title: "Theme",
                blurb: "Choose how SwiftMail appears on this Mac."
            ) {
                SettingsStackCard {
                    HStack(spacing: 20) {
                        ForEach(Appearance.allCases) { scheme in
                            let isSelected = ui.appearance == scheme
                            Button { ui.appearance = scheme } label: {
                                AppearanceCard(scheme: scheme, isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(scheme.title) appearance")
                            .accessibilityValue(isSelected ? "Selected" : "Not selected")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
            }

            SettingsSectionBlock(title: "Messages") {
                SettingsGroup {
                    SettingsCard(
                        title: "Use dark backgrounds for messages",
                        detail: "Adapt message colors when SwiftMail is using Dark appearance."
                    ) {
                        Toggle(
                            "Use dark backgrounds for messages",
                            isOn: $ui.useDarkMessageBackgrounds
                        )
                        .labelsHidden()
                    }
                }
            }
        }
    }
}

private struct AppearanceCard: View {
    let scheme: Appearance
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Preview tile
            ZStack(alignment: .topLeading) {
                tileBackground
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 8) {
                    // Header bar mockup
                    Capsule()
                        .fill(headerBarColor)
                        .frame(width: 60, height: 10)
                        .padding(.top, 16)
                        .padding(.leading, 16)

                    // Inner panel with list rows
                    RoundedRectangle(cornerRadius: 8)
                        .fill(innerPanelColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 80)
                        .padding(.horizontal, 12)
                        .overlay(
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(0..<3, id: \.self) { _ in
                                    HStack(spacing: 8) {
                                        Capsule()
                                            .fill(rowPillColor)
                                            .frame(width: 28, height: 7)
                                        Capsule()
                                            .fill(rowLineColor)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 5)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10),
                            alignment: .leading
                        )
                        .padding(.horizontal, 12)
                }
            }
            .frame(height: 150)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        isSelected ? Color(nsColor: .controlAccentColor) : Color.clear,
                        lineWidth: 2.5
                    )
                    .padding(1)
            )

            // Label
            Text(scheme.title)
                .zenTypography(16)
                .foregroundStyle(isSelected ? ZenPalette.textPrimary : ZenPalette.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Colors per scheme

    @ViewBuilder
    private var tileBackground: some View {
        switch scheme {
        case .system:
            LinearGradient(
                stops: [
                    .init(color: Color(hex: 0x9B9B9B), location: 0.5),
                    .init(color: Color(hex: 0x3A3A3C), location: 0.5)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .light:
            Color(hex: 0xECECEC)
        case .dark:
            Color(hex: 0x3A3A3C)
        }
    }

    private var innerPanelColor: Color {
        switch scheme {
        case .system: Color(hex: 0xC8C8C8).opacity(0.5) // blended mid-point hint
        case .light:  Color(hex: 0xFFFFFF)
        case .dark:   Color(hex: 0x2A2A2E)
        }
    }

    private var headerBarColor: Color {
        switch scheme {
        case .system: Color(hex: 0xAAAAAA)
        case .light:  Color(hex: 0xC0C0C0)
        case .dark:   Color(hex: 0x5A5A5E)
        }
    }

    private var rowPillColor: Color {
        switch scheme {
        case .system: Color(hex: 0xAAAAAA)
        case .light:  Color(hex: 0xAAAAAA)
        case .dark:   Color(hex: 0x5A5A60)
        }
    }

    private var rowLineColor: Color {
        switch scheme {
        case .system: Color(hex: 0xC4C4C4)
        case .light:  Color(hex: 0xD0D0D0)
        case .dark:   Color(hex: 0x48484C)
        }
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
