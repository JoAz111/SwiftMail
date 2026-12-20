// SPDX-License-Identifier: MIT
//
// This file owns the AppKit presentation boundary for the system OAuth browser session.
// It returns only the callback URL; verifier validation and token exchange happen elsewhere.

import AppKit
import AuthenticationServices

@MainActor
final class OAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) { callbackURL, error in
                if let callbackURL { continuation.resume(returning: callbackURL) }
                else if let error { continuation.resume(throwing: error) }
                else { continuation.resume(throwing: CocoaError(.userCancelled)) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            if !session.start() { continuation.resume(throwing: CocoaError(.executableLoad)) }
        }
    }
}
