// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct SignInView: View {
    @Bindable var auth: AuthState
    @State private var access = MailboxAccess.newAccount()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 62, height: 62)
                    .accessibilityHidden(true)
                Text("Add an account")
                    .mailTypography(26, .semibold)
                    .accessibilityAddTraits(.isHeader)
                MailboxAccessFields(access: $access)
                    .disabled(auth.isAuthenticating)
                if let error = auth.lastError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(AppPalette.statusError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Link("Setup guide", destination: access.setupGuide)
                    Spacer()
                    if auth.isAuthenticating { ProgressView().controlSize(.small) }
                    Button("Continue with " + access.providerName) {
                        Task { await auth.signIn(access: access) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!access.isValid || auth.isAuthenticating)
                    .accessibilityIdentifier("connect-account")
                }
            }
            .frame(maxWidth: 390, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 54)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(AppPalette.bgPrimary)
        .overlay(alignment: .top) {
            Color.clear.frame(height: LayoutMetrics.titlebarHeight)
                .contentShape(Rectangle()).gesture(WindowDragGesture())
        }
        .accessibilityIdentifier("account-setup")
        .accessibilityAnnouncement(auth.lastError)
    }
}
