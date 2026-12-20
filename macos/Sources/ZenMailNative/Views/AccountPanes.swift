// SPDX-License-Identifier: MIT

import SwiftUI
import InfomaniakRichHTMLEditor

struct AccountsPane: View {
    private struct AccountEditor: Identifiable {
        let id = UUID()
        let account: Account?
    }

    @Bindable var settings: SettingsStore
    @Bindable var auth: AuthState
    @State private var editor: AccountEditor?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 16) {
                SectionHeader(
                    title: "Connected accounts",
                    blurb: "Accounts connected to SwiftMail."
                )
                Spacer()
                SecondaryButton(title: "Add Account", disabled: settings.accountActionBusy) {
                    editor = AccountEditor(account: nil)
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
                                SecondaryButton(title: "Account settings", disabled: settings.accountActionBusy) {
                                    editor = AccountEditor(account: account)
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
                        detail: "Add an account to start receiving mail."
                    ) {
                        EmptyView()
                    }
                }
            }

            InlineError(message: settings.accountActionError == nil ? nil : auth.lastError ?? settings.accountActionError)
        }
        .sheet(item: $editor) { selected in
            MailboxAccessSheet(account: selected.account, auth: auth, settings: settings)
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
            Text("This removes cached mail, calendars and attachment previews from this Mac. Finish pending mail and calendar changes first. Server data and downloads stay in place.")
        }
    }
}

// MARK: - Signature

struct SignaturePane: View {
    @Environment(\.decorativeMotionAllowed) var motionAllowed
    @Bindable var settings: SettingsStore
    @State private var selectedEmail = ""
    @State var html = ""
    @State private var saving = false
    @State private var savedFlash = false
    @StateObject var attributes = TextAttributes()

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

struct VacationPane: View {
    @Bindable var settings: SettingsStore
    @State private var subject = ""
    @State private var bodyHTML = ""
    @State private var contactsOnly = false
    @State private var domainOnly = false
    @State private var startDate: Date?
    @State private var endDate: Date?
    @State private var saving = false
    @State private var hydrated = false
    @StateObject var attributes = TextAttributes()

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
