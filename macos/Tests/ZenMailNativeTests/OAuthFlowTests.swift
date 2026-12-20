// SPDX-License-Identifier: MIT
//
// This file contains executable tests for O Auth Flow Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import AuthenticationServices
import Testing
@testable import ZenMailNative

@Test func previewEngineReportsACannedAccount() async throws {
    let engine = PreviewZenMailEngine()
    let accounts = try await engine.accounts()
    #expect(!accounts.isEmpty)
    #expect(accounts.first?.email.contains("@") == true)
}

@MainActor
@Test func presenterProvidesAnchor() {
    let application = NSApplication.shared
    let presenter = OAuthPresenter()
    let session = ASWebAuthenticationSession(
        url: URL(string: "https://accounts.example.test")!,
        callbackURLScheme: "zenmail"
    ) { _, _ in }
    let expectedWindow = application.keyWindow ?? application.mainWindow ?? application.windows.first
    let anchor = presenter.presentationAnchor(for: session)

    if let expectedWindow {
        #expect(anchor === expectedWindow)
    } else {
        #expect(!anchor.isVisible)
    }
}
