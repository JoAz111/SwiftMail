// SPDX-License-Identifier: MIT

import SwiftUI

struct MailboxAccessFields: View {
    @Binding var access: GoogleMailboxAccess

    var choosingProvider = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if choosingProvider {
                Picker("Account", selection: Binding(
                    get: { access.isMicrosoft },
                    set: { microsoft in
                        let google = NativeOAuthClient.Configuration.live().clientID ?? ""
                        access = MailboxAccess(microsoft: microsoft, clientID: microsoft ? "" : google)
                    }
                )) {
                    Text("Google").tag(false)
                    Text("Microsoft").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if access.isMicrosoft {
                Text("Application (client) ID").mailTypography(12, .semibold)
                TextField("Microsoft Entra application ID", text: Binding(
                    get: { access.clientID },
                    set: { access.clientID = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                )).textFieldStyle(.roundedBorder).accessibilityIdentifier("microsoft-client-id")
                Text("Use a public client registered for this redirect URI.").mailTypography(12)
                Text("msauth.app.swiftmail.mac://auth").font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Toggle("Use Outlook Calendar", isOn: $access.calendarEnabled)
                    .accessibilityIdentifier("microsoft-calendar")
                Text("SwiftMail requests permission to read, manage and send mail. Calendar access is optional.")
                    .mailTypography(12).fixedSize(horizontal: false, vertical: true)
            } else {
                googleFields
            }
        }
    }

    private var googleFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Google OAuth client ID").mailTypography(12, .semibold)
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
                .foregroundStyle(access.clientID.isEmpty || access.isValid ? AppPalette.textSecondary : AppPalette.statusError)
            Toggle("Use Google Calendar", isOn: $access.calendarEnabled)
                .accessibilityIdentifier("google-calendar")
                .help("Enable Google Calendar API in your project to view calendars and manage events.")
            Toggle("Listen for new mail with IMAP IDLE", isOn: $access.idleEnabled)
                .accessibilityIdentifier("google-imap-idle")
            Text(access.idleEnabled
                 ? "Google requires full mail access, including permanent deletion. SwiftMail uses IMAP only to listen for changes while it’s running."
                 : "SwiftMail checks for changes periodically and when your Mac wakes or reconnects.")
                .foregroundStyle(AppPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .mailTypography(12)
        .foregroundStyle(AppPalette.textPrimary)
    }
}
