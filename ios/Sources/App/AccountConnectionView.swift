import SwiftUI

struct AccountConnectionView: View {
    @Bindable var model: MobileAppModel

    var body: some View {
        ZStack {
            ZenMobilePalette.surfaceSubtle
                .ignoresSafeArea()

            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(ZenMobilePalette.action)

                    ZenSharpZ()
                        .stroke(
                            .white,
                            style: StrokeStyle(
                                lineWidth: 7,
                                lineCap: .square,
                                lineJoin: .miter
                            )
                        )
                        .padding(22)
                }
                .frame(width: 92, height: 92)

                VStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(ZenMobilePalette.textPrimary)

                    Text(message)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(ZenMobilePalette.textMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 310)
                }

                if canSignIn {
                    Button {
                        Task {
                            await model.signIn()
                        }
                    } label: {
                        Label("Connect Gmail", systemImage: "envelope")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(
                                ZenMobilePalette.action,
                                in: RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.phase == .signingIn)
                    .frame(maxWidth: 330)
                    .accessibilityIdentifier("connect-gmail")
                }

                if model.phase == .signingIn || model.phase == .starting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ZenMobilePalette.interactiveInk)
                }
            }
            .padding(24)
        }
    }

    private var title: String {
        switch model.phase {
        case .configurationRequired:
            "Google setup required"
        case .failed:
            "Couldn’t connect"
        case .starting:
            "Opening ZenMail"
        default:
            "Your Gmail, calmer"
        }
    }

    private var message: String {
        switch model.phase {
        case let .configurationRequired(message),
             let .failed(message):
            message
        case .starting:
            "Restoring your account securely."
        case .signingIn:
            "Finish signing in with Google."
        default:
            "Connect your account to bring Gmail into ZenMail. Tokens stay in this iPhone’s Keychain."
        }
    }

    private var canSignIn: Bool {
        switch model.phase {
        case .signedOut, .failed:
            true
        default:
            false
        }
    }
}
