// SPDX-License-Identifier: MIT

import AppKit
import AuthenticationServices
import Testing
@testable import SwiftMail

@Test func previewEngineReportsACannedAccount() async throws {
    let engine = PreviewSwiftMailEngine()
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
        callbackURLScheme: "swiftmail"
    ) { _, _ in }
    let expectedWindow = application.keyWindow ?? application.mainWindow ?? application.windows.first
    let anchor = presenter.presentationAnchor(for: session)

    if let expectedWindow {
        #expect(anchor === expectedWindow)
    } else {
        #expect(!anchor.isVisible)
    }
}
