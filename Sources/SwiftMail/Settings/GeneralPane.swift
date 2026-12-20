// SPDX-License-Identifier: MIT

import SwiftUI

struct GeneralPane: View {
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
                                    .mailTypography(12)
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
                        .mailTypography(12)
                        .foregroundStyle(AppPalette.textMuted)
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

struct MailboxAccessSheet: View {
    let account: Account?
    @Bindable var auth: AuthState
    @Bindable var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var access = MailboxAccess.newAccount()
    @State var loaded = false
    @State var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(account?.email ?? "Add account").mailTypography(17, .semibold)
            MailboxAccessFields(access: $access, choosingProvider: account == nil)
                .disabled(!loaded || auth.isAuthenticating)
                .onChange(of: access) { error = nil }
            InlineError(message: error)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(auth.isAuthenticating)
                Button((account == nil ? "Continue with " : "Reconnect with ") + access.providerName) {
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
        .background(AppPalette.bgPrimary)
        .interactiveDismissDisabled(auth.isAuthenticating)
        .task {
            do {
                if let account { access = try await auth.googleAccess(for: account) }
                loaded = true
            } catch {
                self.error = "Couldn’t read the saved account settings. Check Keychain access and try again."
            }
        }
    }
}
