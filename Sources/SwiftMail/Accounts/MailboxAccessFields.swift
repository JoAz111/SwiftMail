// SPDX-License-Identifier: MIT

import SwiftUI

extension MailboxAccess {
    static func newAccount(microsoft: Bool = false) -> Self {
        let clientID = microsoft ? "" : NativeOAuthClient.Configuration.live().clientID ?? ""
        return Self(microsoft: microsoft, clientID: clientID, calendarAccess: true)
    }

    var setupGuide: URL {
        let provider = isMicrosoft ? "microsoft" : "google"
        return URL(string: "https://github.com/JoAz111/SwiftMail/blob/main/docs/setup/" + provider + "-setup.md")!
    }
}

struct MailboxAccessFields: View {
    @Binding var access: GoogleMailboxAccess

    var choosingProvider = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if choosingProvider {
                Picker("Account", selection: Binding(
                    get: { access.isMicrosoft },
                    set: { microsoft in
                        guard microsoft != access.isMicrosoft else { return }
                        access = .newAccount(microsoft: microsoft)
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
                Toggle("Include Outlook Calendar", isOn: $access.calendarEnabled)
                    .accessibilityIdentifier("microsoft-calendar")
                Text(access.calendarEnabled ? "One sign-in connects Outlook Mail and Calendar." : "Connect Outlook Mail only.")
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
                 ? "Use your Google Cloud iOS client ID. Enable the Gmail API and, for events, the Google Calendar API."
                 : "Enter the full client ID ending in .apps.googleusercontent.com.")
                .foregroundStyle(access.clientID.isEmpty || access.isValid ? AppPalette.textSecondary : AppPalette.statusError)
            Toggle("Include Google Calendar", isOn: $access.calendarEnabled)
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
