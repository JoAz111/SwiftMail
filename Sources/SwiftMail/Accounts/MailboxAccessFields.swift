// SPDX-License-Identifier: MIT

import AppKit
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
    @Binding var access: MailboxAccess
    var choosingProvider = true
    @State private var otherProvider: MailboxAccess?
    @State private var copied = false
    @FocusState private var editingID: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var violet: Color { Color(hex: scheme == .dark ? 0xB9A5FF : 0x6241CE) }
    private var separator: Color { contrast == .increased ? AppPalette.textMuted : AppPalette.borderSolid }
    private var surface: Color { scheme == .dark ? AppPalette.bgSecondary : .white }
    private var microsoft: Bool { access.isMicrosoft }
    private var invalid: Bool { !access.clientID.isEmpty && !access.isValid }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if choosingProvider {
                HStack(spacing: 12) {
                    providerButton(microsoft: false)
                    providerButton(microsoft: true)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Account provider")
            }
            clientField
            services
        }
        .font(.system(size: 13))
    }

    private func providerButton(microsoft: Bool) -> some View {
        let selected = self.microsoft == microsoft
        let name = microsoft ? "Microsoft" : "Google"
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Button {
            guard !selected else { return }
            let next = otherProvider ?? .newAccount(microsoft: microsoft)
            otherProvider = access
            access = next
        } label: {
            HStack(spacing: 10) {
                ProviderMark(microsoft: microsoft)
                Text(name).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 2)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? violet : separator)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity).frame(height: 56)
            .background {
                shape.fill(surface).overlay(shape.fill(violet.opacity(selected ? 0.045 : 0)))
            }
            .overlay(shape.strokeBorder(selected ? violet : separator, lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(MailButtonStyle(.action))
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(microsoft ? "select-microsoft" : "select-google")
    }

    private var clientField: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let prompt = microsoft ? "Microsoft Entra application ID" : "…apps.googleusercontent.com"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Client ID").fontWeight(.semibold)
                Spacer()
                Link(destination: access.setupGuide) {
                    HStack(spacing: 3) {
                        Text("Setup guide")
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(violet)
                .accessibilityLabel(access.providerName + " setup guide")
            }
            HStack(spacing: 8) {
                TextField("Client ID", text: Binding(get: { access.clientID }, set: setClientID),
                          prompt: Text(prompt).foregroundColor(AppPalette.textMuted))
                    .textFieldStyle(.plain)
                    .focused($editingID)
                    .accessibilityLabel(access.providerName + " client ID")
                    .accessibilityIdentifier(microsoft ? "microsoft-client-id" : "google-client-id")
                if access.clientID.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { setClientID(first) }
                    }
                    .labelStyle(.titleOnly)
                    .controlSize(.small)
                } else {
                    Button {
                        access.clientID = ""
                        editingID = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(AppPalette.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear client ID")
                }
            }
            .padding(.leading, 13).padding(.trailing, 10)
            .frame(height: 42)
            .background(surface, in: shape)
            .overlay(shape.strokeBorder(invalid ? AppPalette.statusError : editingID ? violet : separator,
                                        lineWidth: editingID || invalid ? 1.5 : 1))
            if invalid {
                Text(microsoft ? "Enter the application ID from Microsoft Entra."
                               : "Enter the full ID ending in .apps.googleusercontent.com.")
                    .foregroundStyle(AppPalette.statusError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func setClientID(_ value: String) {
        access.clientID = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var services: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: $access.calendarEnabled) {
                row(icon: "calendar", color: AppPalette.calendarDate) {
                    Text(microsoft ? "Include Outlook Calendar" : "Include Google Calendar")
                }
            }
            .accessibilityIdentifier(microsoft ? "microsoft-calendar" : "google-calendar")
            .help(microsoft ? "Request calendar access with Outlook Mail." : "Enable the Calendar API in Google Cloud.")
            Divider().padding(.leading, 36)
            if microsoft {
                redirectRow
            } else {
                Toggle(isOn: $access.idleEnabled) {
                    row(icon: "bolt.fill", color: Color(hex: 0x7555DC)) {
                        Text("Instant mail")
                        Text("IMAP IDLE").font(.system(size: 11)).foregroundStyle(AppPalette.textMuted)
                    }
                }
                .accessibilityIdentifier("google-imap-idle")
                .help("Listen for new mail while SwiftMail is open. Otherwise, check periodically and on reconnect.")
                if access.idleEnabled {
                    Text("Google requires full mail access, including permanent deletion. SwiftMail uses IMAP only to listen for changes.")
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 36).padding(.bottom, 13)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(Color(hex: 0x7555DC))
        .padding(.horizontal, 14)
        .background(surface, in: shape)
        .overlay(shape.strokeBorder(separator))
    }

    private var redirectRow: some View {
        let uri = NativeOAuthClient.microsoftScheme + "://auth"
        return HStack {
            row(icon: "arrow.turn.up.right", color: Color(hex: 0x6D7C91)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Redirect URI")
                    Text(uri).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(AppPalette.textSecondary)
                        .textSelection(.enabled)
                }
            }
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                copied = pasteboard.setString(uri, forType: .string)
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(violet).frame(width: 28, height: 28)
            }
            .buttonStyle(MailButtonStyle(.icon))
            .accessibilityLabel(copied ? "Copied" : "Copy redirect URI")
            .help("Copy redirect URI")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }

    private func row(icon: String, color: Color, @ViewBuilder label: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(color, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            label()
            Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium))
        .frame(minHeight: 50)
    }
}

private struct ProviderMark: View {
    let microsoft: Bool
    private static let googleMark = mark("GoogleSignIn", "png")
    private static let microsoftMark = mark("MicrosoftSignIn", "svg")

    private static func mark(_ name: String, _ ext: String) -> NSImage? {
        Bundle.module.url(forResource: name, withExtension: ext).flatMap(NSImage.init(contentsOf:))
    }

    var body: some View {
        if let image = microsoft ? Self.microsoftMark : Self.googleMark {
            // Google's sign-in asset includes a padded outer circle.
            let size: CGFloat = microsoft ? 23 : 42
            Image(nsImage: image).renderingMode(.original).resizable()
                .frame(width: size, height: size)
                .frame(width: 29, height: 29)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
        }
    }
}
