// SPDX-License-Identifier: MIT

// Presents the signed-out entry point and initiates Google authentication through
// `AuthState`. OAuth presentation, token exchange, and account refresh stay outside this
// file; the view only reflects progress and user-visible errors.

import AppKit
import SwiftUI

/// First-run authentication presented as the opening chapter of onboarding,
/// not a disconnected utility prompt.
struct SignInView: View {
    @Bindable var auth: AuthState
    @State private var access = GoogleMailboxAccess(clientID: NativeOAuthClient.Configuration.live().clientID ?? "")

    var body: some View {
        ZStack {
            OnboardingBackdrop()

            HStack(spacing: 0) {
                productStory
                    .frame(maxWidth: .infinity)

                signInPanel
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: LayoutMetrics.titlebarHeight)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents(true)
            }
        }
        .accessibilityIdentifier("onboarding-sign-in")
        .accessibilityAnnouncement(auth.lastError)
    }

    private var productStory: some View {
        ZStack(alignment: .leading) {
            OnboardingVisualStyle.ink

            VStack(alignment: .leading, spacing: 0) {
                SwiftMailBrand(tone: .onInk)

                Spacer(minLength: 42)

                Text("A quieter inbox,\nat full speed.")
                    .mailTypography(42, .semibold)
                    .tracking(-1.25)
                    .foregroundStyle(OnboardingVisualStyle.inkText)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Screen the noise, work from the keyboard, and keep every thread exactly where you left it.")
                    .mailTypography(15)
                    .foregroundStyle(OnboardingVisualStyle.inkSecondary)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
                    .frame(maxWidth: 410, alignment: .leading)

                Spacer(minLength: 34)

                SignInMailPreview()
            }
            .frame(maxWidth: 560, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 56)
            .padding(.vertical, 48)
        }
    }

    private var signInPanel: some View {
        ZStack {
            AppPalette.bgPrimary

            VStack(alignment: .leading, spacing: 0) {
                Spacer()

                Text("WELCOME TO SWIFTMAIL")
                    .mailTypography(10, .bold)
                    .tracking(1.5)
                    .foregroundStyle(AppPalette.textMuted)

                Text("Bring your inbox into focus.")
                    .mailTypography(30, .semibold)
                    .tracking(-0.65)
                    .foregroundStyle(AppPalette.textPrimary)
                    .padding(.top, 12)
                    .accessibilityAddTraits(.isHeader)

                Text("Connect Gmail or Outlook to begin. Sign in directly with your provider.")
                    .mailTypography(14)
                    .foregroundStyle(AppPalette.textSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)

                MailboxAccessFields(access: $access)
                    .disabled(auth.isAuthenticating)
                    .padding(.top, 18)

                Button {
                    Task { await auth.signIn(access: access) }
                } label: {
                    HStack(spacing: 10) {
                        if auth.isAuthenticating {
                            ProgressView()
                                .controlSize(.small)
                                .tint(OnboardingVisualStyle.ink)
                        } else if access.isMicrosoft {
                            Image(systemName: "envelope").font(.system(size: 16))
                        } else {
                            Image(nsImage: Self.gmailLogo)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 18, height: 18)
                        }

                        Text(auth.isAuthenticating ? "Connecting…" : "Continue with " + access.providerName)
                            .mailTypography(13, .semibold)

                        Spacer()

                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(AppPalette.textPrimary)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(AppPalette.bgSecondary, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(AppPalette.borderSolid, lineWidth: 1)
                    }
                }
                .buttonStyle(MailButtonStyle(.action))
                .disabled(auth.isAuthenticating || !access.isValid)
                .padding(.top, 18)
                .accessibilityIdentifier("onboarding-google-sign-in")

                if let error = auth.lastError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .mailTypography(11)
                        .foregroundStyle(AppPalette.textSecondary)
                        .padding(.top, 14)
                        .accessibilityIdentifier("onboarding-sign-in-error")
                }

                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Sign in with OAuth · Disconnect anytime")
                }
                .mailTypography(10)
                .foregroundStyle(AppPalette.textMuted)
                .padding(.top, 18)

                Spacer()
            }
            .frame(maxWidth: 460, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 52)
            .padding(.vertical, 48)
        }
    }

    private static let gmailLogo: NSImage = {
        guard let url = Bundle.module.url(forResource: "gmail", withExtension: "png"),
              let image = NSImage(contentsOf: url)
        else { return NSImage() }
        return image
    }()
}

/// Tiny inbox vignette: the visual promise is organization, not decorative art.
private struct SignInMailPreview: View {
    private let rows = [
        ("Sarah Chen", "Quick question about this weekend", true),
        ("Flight deals", "A fare alert you can review later", false),
        ("Amazon", "Your order has been delivered", false),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("INBOX")
                    .mailTypography(9, .bold)
                    .tracking(1.2)
                Spacer()
                Text("3 focused")
                    .mailTypography(10, .medium)
            }
            .foregroundStyle(OnboardingVisualStyle.inkMuted)
            .padding(.bottom, 10)

            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 28, height: 28)
                        .overlay {
                            Text(String(row.0.prefix(1)))
                                .mailTypography(10, .semibold)
                                .foregroundStyle(OnboardingVisualStyle.inkSecondary)
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.0)
                            .mailTypography(11, row.2 ? .semibold : .medium)
                            .foregroundStyle(OnboardingVisualStyle.inkText)
                        Text(row.1)
                            .mailTypography(10)
                            .foregroundStyle(OnboardingVisualStyle.inkMuted)
                            .lineLimit(1)
                    }

                    Spacer()

                    if row.2 {
                        Circle()
                            .fill(Color.white.opacity(0.82))
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.vertical, 10)

                if row.0 != rows.last?.0 {
                    Divider().overlay(OnboardingVisualStyle.inkHairline)
                }
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(OnboardingVisualStyle.inkHairline, lineWidth: 1)
        }
    }
}
