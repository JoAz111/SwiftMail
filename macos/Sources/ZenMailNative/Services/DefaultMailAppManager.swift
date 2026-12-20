// SPDX-License-Identifier: MIT
//
// This file defines the Default Mail App Manager service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import AppKit

@MainActor
protocol DefaultMailAppManaging: AnyObject {
    func isDefaultMailApp() -> Bool
    func makeDefaultMailApp() async throws
    func openSystemSettings() async throws
}

/// Documented Launch Services bridge for the `mailto` scheme. This avoids
/// private System Settings URL schemes and lets macOS own handler selection.
@MainActor
final class SystemDefaultMailAppManager: DefaultMailAppManaging {
    func isDefaultMailApp() -> Bool {
        guard Bundle.main.bundleIdentifier != nil,
              let sample = URL(string: "mailto:default-handler-check@example.invalid"),
              let current = NSWorkspace.shared.urlForApplication(toOpen: sample)
        else { return false }
        return current.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    func makeDefaultMailApp() async throws {
        guard Bundle.main.bundleIdentifier != nil else {
            throw CocoaError(.executableNotLoadable)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.setDefaultApplication(
                at: Bundle.main.bundleURL,
                toOpenURLsWithScheme: "mailto"
            ) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    func openSystemSettings() async throws {
        guard let settingsURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.systempreferences"
        ) else { throw CocoaError(.fileNoSuchFile) }
        _ = try await NSWorkspace.shared.openApplication(
            at: settingsURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }
}
