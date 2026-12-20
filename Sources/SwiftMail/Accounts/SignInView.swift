// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct SignInView: View {
    @Bindable var auth: AuthState
    @State private var access = MailboxAccess.newAccount()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: auth.lastError == nil ? 22 : 12) {
                VStack(spacing: 7) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 76, height: 76)
                        .accessibilityHidden(true)
                    Text("Add an account")
                        .font(.system(size: 28, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(access.calendarEnabled ? "Connect your mail and calendar to SwiftMail."
                                                : "Connect your mailbox to SwiftMail.")
                        .font(.system(size: 14))
                        .foregroundStyle(AppPalette.textSecondary)
                        .multilineTextAlignment(.center)
                }
                MailboxAccessFields(access: $access)
                    .disabled(auth.isAuthenticating)
                    .onChange(of: access) { auth.lastError = nil }
                if let error = auth.lastError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(AppPalette.statusError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                connectButton
            }
            .frame(maxWidth: 412)
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background { SetupBackground(dark: scheme == .dark) }
        .overlay(alignment: .top) {
            Color.clear.frame(height: LayoutMetrics.titlebarHeight)
                .contentShape(Rectangle()).gesture(WindowDragGesture())
        }
        .accessibilityIdentifier("account-setup")
        .accessibilityAnnouncement(auth.lastError)
    }

    private var connectButton: some View {
        let busy = auth.isAuthenticating
        let enabled = access.isValid && !busy
        let dark = scheme == .dark
        let muted = Color(hex: dark ? 0xBFB9D2 : 0x685C87)
        let inactive = Color(hex: dark ? 0x363144 : 0xE8E3F7)
        return Button {
            Task { await auth.signIn(access: access) }
        } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small) }
                Text((busy ? "Connecting to " : "Continue with ") + access.providerName)
                if !busy {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(enabled ? Color.white : muted)
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(enabled ? Color(hex: 0x6846D6) : inactive,
                        in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(MailButtonStyle(.action))
        .keyboardShortcut(.defaultAction)
        .disabled(!enabled)
        .accessibilityIdentifier("connect-account")
    }
}

/// The two paper edges echo the folds of SwiftMail's envelope. They stay
/// outside the form and are only redrawn when the window changes size.
private struct SetupBackground: View {
    let dark: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Color(hex: dark ? 0x19191D : 0xF9F9FC)
            if !reduceTransparency {
                Canvas { context, size in
                    let width = size.width
                    let height = size.height
                    let center = CGPoint(x: width / 2, y: height * 0.16)
                    let iris = Color(hex: dark ? 0x8265EB : 0x9F83F6)
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                        Gradient(colors: [iris.opacity(dark ? 0.20 : 0.16), iris.opacity(0)]),
                        center: center, startRadius: 0, endRadius: min(420, width * 0.5)
                    ))
                    for side in [CGFloat(1), -1] {
                        var layer = context
                        if side < 0 {
                            layer.translateBy(x: width, y: 0)
                            layer.scaleBy(x: -1, y: 1)
                        }
                        let edge = min(width * 0.42, height * 0.85)
                        let top = height * (side > 0 ? 0.36 : 0.46)
                        let tint = side > 0 ? iris : Color(hex: 0x788AFA)
                        var fold = Path()
                        fold.move(to: CGPoint(x: 0, y: top))
                        fold.addCurve(to: CGPoint(x: edge, y: height),
                                      control1: CGPoint(x: edge * 0.23, y: height * 0.72),
                                      control2: CGPoint(x: edge * 0.61, y: height * 0.8))
                        fold.addLine(to: CGPoint(x: 0, y: height))
                        fold.closeSubpath()
                        layer.fill(fold, with: .linearGradient(
                            Gradient(colors: [tint.opacity(0.29), tint.opacity(0.09), tint.opacity(0)]),
                            startPoint: CGPoint(x: 0, y: height), endPoint: CGPoint(x: edge * 0.63, y: top)
                        ))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
