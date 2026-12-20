// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// Compact, singleton product identity surface opened from the application menu.
struct SwiftMailAboutView: View {
    static let windowID = "about"

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: Self.appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .shadow(color: Color.black.opacity(0.14), radius: 7, y: 3)
                .accessibilityLabel("SwiftMail app icon")

            Text("SwiftMail")
                .mailTypography(21, .semibold)
                .foregroundStyle(AppPalette.textPrimary)
                .padding(.top, 15)

            Text(Self.versionLine)
                .mailTypography(12)
                .foregroundStyle(AppPalette.textSecondary)
                .padding(.top, 6)
                .accessibilityLabel(Self.accessibleVersionLine)

            Text("Email, finally under control.")
                .mailTypography(13)
                .foregroundStyle(AppPalette.textPrimary)
                .padding(.top, 15)

            Text(Self.copyrightLine)
                .mailTypography(12)
                .foregroundStyle(AppPalette.textSecondary)
                .padding(.top, 15)
        }
        .padding(.top, 32)
        .padding(.horizontal, 30)
        .frame(width: 360, height: 300, alignment: .top)
        .background(AppPalette.bgPrimary)
    }

    private static var appIcon: NSImage {
        NSApplication.shared.applicationIconImage
    }

    private static let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "Development"

    private static let build =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    private static var versionLine: String {
        guard let build, !build.isEmpty else { return "Version \(version)" }
        return "Version \(version) (\(build))"
    }

    private static var accessibleVersionLine: String {
        guard let build, !build.isEmpty else { return "Version \(version)" }
        return "Version \(version), build \(build)"
    }

    private static let copyrightLine = "© 2026 SwiftMail contributors · MIT License"
}

struct SwiftMailAboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About SwiftMail") {
                openWindow(id: SwiftMailAboutView.windowID)
            }
        }
    }
}
